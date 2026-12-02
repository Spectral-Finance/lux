defmodule Lux.Integrations.Twitter do
  @moduledoc """
  Twitter API v2 tweet management and user interactions.

  Supply an explicit OAuth user `:token` on each call. JSON payloads may use
  atom or string keys. Extra tweet fields (media, polls, reply controls) pass
  through to X. Reads accept `:params`, such as `[{"user.fields", "description"}]`.

  Profile lookup and follow management use v2. X does not expose legacy profile
  name/avatar editing through these v2 endpoints. Tweet editing is subject to
  X's account eligibility and edit window and creates a new revision ID.
  """
  alias Lux.Integrations.Twitter.{Client, Error}

  @doc "Creates a tweet, including media IDs, replies, or polls in the payload."
  @spec create_tweet(map(), keyword()) :: Client.result()
  def create_tweet(attributes, opts \\ []) when is_map(attributes),
    do: Client.request(:post, "/2/tweets", Keyword.put(opts, :json, normalize(attributes)))

  @doc "Edits an eligible tweet using X's create-or-edit endpoint."
  @spec edit_tweet(String.t(), map(), keyword()) :: Client.result()
  def edit_tweet(id, attributes, opts \\ []) do
    attributes
    |> normalize()
    |> Map.put("edit_options", %{previous_post_id: id})
    |> create_tweet(opts)
  end

  @doc "Creates a quote tweet."
  @spec quote_tweet(String.t(), map(), keyword()) :: Client.result()
  def quote_tweet(id, attributes, opts \\ []),
    do: attributes |> normalize() |> Map.put("quote_tweet_id", id) |> create_tweet(opts)

  @doc "Deletes a tweet belonging to the authenticated user."
  @spec delete_tweet(String.t(), keyword()) :: Client.result()
  def delete_tweet(id, opts \\ []), do: Client.request(:delete, "/2/tweets/" <> segment(id), opts)

  @doc "Looks up a tweet, optionally selecting fields via `:params`."
  @spec get_tweet(String.t(), keyword()) :: Client.result()
  def get_tweet(id, opts \\ []), do: Client.request(:get, "/2/tweets/" <> segment(id), opts)

  @doc """
  Publishes tweets sequentially, replying to each preceding tweet.

  A failure returns `{:error, {:thread_failed, %{completed: responses,
  failed_index: zero_based_index, error: reason}}}`. Successfully published
  tweets remain published; no rollback or automatic replay is attempted.
  """
  @spec create_thread([map()], keyword()) :: {:ok, [map()]} | {:error, term()}
  def create_thread(tweets, opts \\ []) do
    if valid_thread?(tweets) do
      tweets
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, [], nil}, &publish_next(&1, &2, opts))
      |> case do
        {:ok, completed, _} -> {:ok, Enum.reverse(completed)}
        error -> error
      end
    else
      {:error, %Error{kind: :invalid_thread}}
    end
  end

  @doc "Retrieves the authenticated user's profile."
  @spec me(keyword()) :: Client.result()
  def me(opts \\ []), do: Client.request(:get, "/2/users/me", opts)

  @doc "Retrieves a user's profile by ID."
  @spec get_user(String.t(), keyword()) :: Client.result()
  def get_user(id, opts \\ []), do: Client.request(:get, "/2/users/" <> segment(id), opts)

  @doc "Retrieves a user's profile by username."
  @spec user_by_username(String.t(), keyword()) :: Client.result()
  def user_by_username(username, opts \\ []),
    do: Client.request(:get, "/2/users/by/username/" <> segment(username), opts)

  @doc "Follows a target user; the source ID must belong to the token's user."
  @spec follow(String.t(), String.t(), keyword()) :: Client.result()
  def follow(source_id, target_id, opts \\ []) do
    Client.request(
      :post,
      "/2/users/" <> segment(source_id) <> "/following",
      Keyword.put(opts, :json, %{target_user_id: target_id})
    )
  end

  @doc "Unfollows a target user."
  @spec unfollow(String.t(), String.t(), keyword()) :: Client.result()
  def unfollow(source_id, target_id, opts \\ []),
    do:
      Client.request(
        :delete,
        "/2/users/" <> segment(source_id) <> "/following/" <> segment(target_id),
        opts
      )

  defp valid_thread?(tweets) when is_list(tweets) and tweets != [] do
    Enum.all?(tweets, fn
      attributes when is_map(attributes) ->
        attributes |> Map.get("reply", Map.get(attributes, :reply, %{})) |> is_map()

      _ ->
        false
    end)
  end

  defp valid_thread?(_), do: false

  defp publish_next({attributes, index}, {:ok, completed, previous}, opts) do
    result = attributes |> normalize() |> reply_to(previous) |> create_tweet(opts)

    case result do
      {:ok, %{body: %{"data" => %{"id" => id}}} = response}
      when is_binary(id) and byte_size(id) > 0 ->
        {:cont, {:ok, [response | completed], id}}

      failure ->
        {:halt,
         {:error,
          {:thread_failed,
           %{
             completed: Enum.reverse(completed),
             failed_index: index,
             error: thread_error(failure)
           }}}}
    end
  end

  defp reply_to(attributes, nil), do: attributes

  defp reply_to(attributes, previous) do
    Map.update(
      attributes,
      "reply",
      %{"in_reply_to_tweet_id" => previous},
      &Map.put(&1, "in_reply_to_tweet_id", previous)
    )
  end

  defp thread_error({:error, reason}), do: reason
  defp thread_error(_), do: %Error{kind: :invalid_response}

  defp segment(value), do: URI.encode(value, &URI.char_unreserved?/1)

  defp normalize(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {to_string(key), normalize(value)} end)

  defp normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)
  defp normalize(value), do: value
end
