defmodule Lux.Integrations.Twitter.MediaTest do
  use ExUnit.Case, async: true
  @moduletag :unit
  alias Lux.Integrations.Twitter.{Media, Error}
  defp options, do: [token: "unit-token", plug: {Req.Test, __MODULE__}]

  test "streaming helpers require explicit user authentication" do
    assert {:error, %Error{kind: :missing_token}} =
             Media.initialize(3, "image/png", "tweet_image")

    assert {:error, %Error{kind: :missing_token}} = Media.finalize("123")
    assert {:error, %Error{kind: :missing_token}} = Media.status("123")
  end

  defp body(conn) do
    {:ok, bytes, _} = Plug.Conn.read_body(conn)
    Jason.decode!(bytes)
  end

  for {type, category} <- [
        {"image/png", "tweet_image"},
        {"image/gif", "tweet_gif"},
        {"video/mp4", "tweet_video"}
      ] do
    test "uploads #{type} through initialize, ordered base64 chunks, finalize, and status" do
      Req.Test.expect(__MODULE__, fn conn ->
        assert conn.method == "POST" and conn.request_path == "/2/media/upload/initialize"

        assert body(conn) == %{
                 "total_bytes" => 5,
                 "media_type" => unquote(type),
                 "media_category" => unquote(category)
               }

        Req.Test.json(conn, %{data: %{id: "123"}})
      end)

      for {chunk, index} <- [{<<0, 1>>, 0}, {<<2, 3>>, 1}, {<<255>>, 2}] do
        Req.Test.expect(__MODULE__, fn conn ->
          assert conn.method == "POST" and conn.request_path == "/2/media/upload/123/append"
          assert body(conn) == %{"segment_index" => index, "media" => Base.encode64(chunk)}
          Plug.Conn.send_resp(conn, 204, "")
        end)
      end

      Req.Test.expect(__MODULE__, fn conn ->
        assert conn.method == "POST" and conn.request_path == "/2/media/upload/123/finalize"

        Req.Test.json(conn, %{
          data: %{id: "123", processing_info: %{state: "pending", check_after_secs: 2}}
        })
      end)

      Req.Test.expect(__MODULE__, fn conn ->
        assert conn.method == "GET" and conn.request_path == "/2/media/upload"
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.query_params == %{"media_id" => "123"}
        Req.Test.json(conn, %{data: %{processing_info: %{state: "succeeded"}}})
      end)

      parent = self()

      assert {:ok, %{body: %{"data" => %{"id" => "123"}}}} =
               Media.upload(
                 <<0, 1, 2, 3, 255>>,
                 unquote(type),
                 options() ++ [chunk_size: 2, sleep: &send(parent, {:slept, &1})]
               )

      assert_received {:slept, 2000}
      Req.Test.verify!(__MODULE__)
    end
  end

  test "validates media and segment size before any request" do
    for {bytes, type, opts} <- [
          {"", "image/png", []},
          {"a", "bad/type", []},
          {"a", "image/png", [chunk_size: 0]},
          {"a", "image/png", [chunk_size: 4_194_305]},
          {"a", "image/png", [max_polls: -1]},
          {nil, "image/png", []}
        ] do
      assert {:error, %Error{kind: :invalid_media}} = Media.upload(bytes, type, opts)
    end

    assert {:error, %Error{kind: :invalid_media_segment}} = Media.append("1", -1, "abc")
    assert {:error, %Error{kind: :invalid_media_segment}} = Media.append("1", 0, "")
  end

  test "simple image completes without a processing poll" do
    stub_upload(%{id: "123"})

    assert {:ok, %{body: %{"data" => %{"id" => "123"}}}} =
             Media.upload("abc", "image/jpeg", options())

    Req.Test.verify!(__MODULE__)
  end

  test "processing failure includes upload ID and stops" do
    stub_upload(%{id: "123", processing_info: %{state: "failed", error: %{message: "Bad media"}}})

    assert {:error,
            {:media_upload_failed, %{media_id: "123", error: %Error{kind: :media_processing}}}} =
             Media.upload("abc", "image/png", options())

    Req.Test.verify!(__MODULE__)
  end

  test "bounded polling returns a resumable pending failure" do
    stub_upload(%{id: "123", processing_info: %{state: "in_progress", check_after_secs: 0}})

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "GET"
      Req.Test.json(conn, %{data: %{processing_info: %{state: "pending", check_after_secs: 1}}})
    end)

    assert {:error,
            {:media_upload_failed, %{media_id: "123", error: %Error{kind: :processing_pending}}}} =
             Media.upload("abc", "video/mp4", options() ++ [max_polls: 1, sleep: fn 0 -> :ok end])

    Req.Test.verify!(__MODULE__)
  end

  test "append error retains ID and never finalizes or retries" do
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{data: %{id: "123"}}))

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/2/media/upload/123/append"
      conn |> Plug.Conn.put_status(429) |> Req.Test.json(%{title: "Rate limited"})
    end)

    assert {:error,
            {:media_upload_failed, %{media_id: "123", error: %Error{kind: :rate_limited}}}} =
             Media.upload("abc", "image/png", options())

    Req.Test.verify!(__MODULE__)
  end

  test "malformed initialization, finalization and processing responses are reported" do
    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{data: %{}}))
    assert {:error, %Error{kind: :invalid_response}} = Media.upload("abc", "image/png", options())

    for data <- [
          %{processing_info: %{state: "unknown"}},
          %{processing_info: %{state: "pending", check_after_secs: "bad"}}
        ] do
      stub_upload(data)

      assert {:error, {:media_upload_failed, %{error: %Error{kind: :invalid_response}}}} =
               Media.upload("abc", "image/png", options())

      Req.Test.verify!(__MODULE__)
    end

    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{data: %{id: "123"}}))
    Req.Test.expect(__MODULE__, &Plug.Conn.send_resp(&1, 204, ""))
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{}))

    assert {:error, {:media_upload_failed, %{error: %Error{kind: :invalid_response}}}} =
             Media.upload("abc", "image/png", options())
  end

  test "propagates initialization and status transport failures" do
    Req.Test.expect(__MODULE__, &Req.Test.transport_error(&1, :timeout))
    assert {:error, %Error{kind: :transport}} = Media.upload("abc", "image/png", options())
    stub_upload(%{id: "123", processing_info: %{state: "pending", check_after_secs: 0}})
    Req.Test.expect(__MODULE__, &Req.Test.transport_error(&1, :timeout))

    assert {:error, {:media_upload_failed, %{error: %Error{kind: :transport}}}} =
             Media.upload("abc", "image/png", options() ++ [sleep: fn 0 -> :ok end])

    Req.Test.verify!(__MODULE__)
  end

  defp stub_upload(final_data) do
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{data: %{id: "123"}}))
    Req.Test.expect(__MODULE__, &Plug.Conn.send_resp(&1, 204, ""))
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{data: final_data}))
  end
end
