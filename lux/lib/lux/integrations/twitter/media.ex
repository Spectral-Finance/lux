defmodule Lux.Integrations.Twitter.Media do
  @moduledoc """
  API v2 chunked image, GIF, and video upload.

  `upload/3` initializes an upload, appends base64-encoded segments, finalizes,
  and polls processing status with the server's `check_after_secs`. `:max_polls`
  bounds polling (default 10); `:chunk_size` defaults to 4 MB. A failed upload
  retains the upload ID in its error so callers can inspect it without replaying
  a mutation. No legacy OAuth 1.0a upload endpoint is used.
  """
  alias Lux.Integrations.Twitter.{Client, Error}
  @max_chunk 4 * 1_024 * 1_024
  @categories %{
    "image/jpeg" => "tweet_image",
    "image/png" => "tweet_image",
    "image/webp" => "tweet_image",
    "image/gif" => "tweet_gif",
    "video/mp4" => "tweet_video"
  }

  @doc "Uploads bytes and waits for processing; use the returned `body[\"data\"][\"id\"]` in a tweet."
  @spec upload(binary(), String.t(), keyword()) :: Client.result() | {:error, term()}
  def upload(bytes, media_type, opts \\ []) do
    chunk_size = Keyword.get(opts, :chunk_size, @max_chunk)
    max_polls = Keyword.get(opts, :max_polls, 10)

    if valid_media?(bytes, media_type, chunk_size, max_polls) do
      start_upload(bytes, media_type, chunk_size, max_polls, opts)
    else
      {:error, %Error{kind: :invalid_media}}
    end
  end

  @doc "Initializes an upload; exposed for streaming callers."
  @spec initialize(pos_integer(), String.t(), String.t(), keyword()) :: Client.result()
  def initialize(size, media_type, category, opts \\ []) do
    Client.request(
      :post,
      "/2/media/upload/initialize",
      Keyword.put(opts, :json, %{
        total_bytes: size,
        media_type: media_type,
        media_category: category
      })
    )
  end

  @doc "Appends up to 4 MB of raw bytes as a base64 JSON segment."
  @spec append(String.t(), non_neg_integer(), binary(), keyword()) :: Client.result()
  def append(id, index, bytes, opts \\ []) do
    if is_binary(bytes) and byte_size(bytes) in 1..@max_chunk and is_integer(index) and index >= 0 do
      Client.request(
        :post,
        "/2/media/upload/" <> segment(id) <> "/append",
        Keyword.put(opts, :json, %{segment_index: index, media: Base.encode64(bytes)})
      )
    else
      {:error, %Error{kind: :invalid_media_segment}}
    end
  end

  @doc "Finalizes an upload after all segments have been appended."
  @spec finalize(String.t(), keyword()) :: Client.result()
  def finalize(id, opts \\ []),
    do: Client.request(:post, "/2/media/upload/" <> segment(id) <> "/finalize", opts)

  @doc "Returns media processing status using the v2 query endpoint."
  @spec status(String.t(), keyword()) :: Client.result()
  def status(id, opts \\ []),
    do: Client.request(:get, "/2/media/upload", Keyword.put(opts, :params, media_id: id))

  defp valid_media?(bytes, type, chunk_size, max_polls) do
    is_binary(bytes) and byte_size(bytes) > 0 and Map.has_key?(@categories, type) and
      is_integer(chunk_size) and chunk_size in 1..@max_chunk and
      is_integer(max_polls) and max_polls >= 0
  end

  defp start_upload(bytes, type, chunk_size, max_polls, opts) do
    case initialize(byte_size(bytes), type, @categories[type], opts) do
      {:ok, %{body: %{"data" => %{"id" => id}}}} when is_binary(id) and byte_size(id) > 0 ->
        finish_upload(bytes, id, chunk_size, max_polls, opts)

      {:ok, _} ->
        {:error, %Error{kind: :invalid_response}}

      error ->
        error
    end
  end

  defp finish_upload(bytes, id, chunk_size, max_polls, opts) do
    result =
      with :ok <- upload_segments(bytes, id, 0, chunk_size, opts),
           {:ok, response} <- finalize(id, opts),
           do: await(id, response, max_polls, opts)

    case result do
      {:ok, _} = success -> success
      {:error, error} -> {:error, {:media_upload_failed, %{media_id: id, error: error}}}
    end
  end

  defp upload_segments(<<>>, _id, _index, _chunk_size, _opts), do: :ok

  defp upload_segments(bytes, id, index, chunk_size, opts) do
    length = min(byte_size(bytes), chunk_size)
    <<chunk::binary-size(length), rest::binary>> = bytes

    with {:ok, _} <- append(id, index, chunk, opts),
         do: upload_segments(rest, id, index + 1, chunk_size, opts)
  end

  defp await(id, %{body: %{"data" => data}} = response, polls, opts) when is_map(data) do
    case data["processing_info"] do
      nil ->
        {:ok, put_in(response.body["data"]["id"], id)}

      %{"state" => "succeeded"} ->
        {:ok, put_in(response.body["data"]["id"], id)}

      %{"state" => "failed"} = info ->
        {:error, %Error{kind: :media_processing, body: info}}

      %{"state" => state} = info when state in ["pending", "in_progress"] ->
        poll(id, info, polls, opts)

      _ ->
        {:error, %Error{kind: :invalid_response}}
    end
  end

  defp await(_, _, _, _), do: {:error, %Error{kind: :invalid_response}}

  defp poll(_id, info, 0, _opts), do: {:error, %Error{kind: :processing_pending, body: info}}

  defp poll(id, info, polls, opts) do
    delay = Map.get(info, "check_after_secs", 1)

    if is_integer(delay) and delay >= 0 do
      Keyword.get(opts, :sleep, &Process.sleep/1).(delay * 1_000)
      with {:ok, response} <- status(id, opts), do: await(id, response, polls - 1, opts)
    else
      {:error, %Error{kind: :invalid_response}}
    end
  end

  defp segment(value), do: URI.encode(value, &URI.char_unreserved?/1)
end
