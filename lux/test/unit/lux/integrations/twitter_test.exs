defmodule Lux.Integrations.TwitterTest do
  use ExUnit.Case, async: true

  @moduletag :unit
  alias Lux.Integrations.Twitter

  defp options, do: [token: "unit-token", plug: {Req.Test, __MODULE__}]

  defp body(conn) do
    {:ok, bytes, _} = Plug.Conn.read_body(conn)
    Jason.decode!(bytes)
  end

  test "public API never falls back to an application-wide token" do
    for {function, args} <- [
          {:create_tweet, [%{text: "test"}]},
          {:edit_tweet, ["1", %{text: "test"}]},
          {:quote_tweet, ["1", %{text: "test"}]},
          {:delete_tweet, ["1"]},
          {:get_tweet, ["1"]},
          {:me, []},
          {:get_user, ["1"]},
          {:user_by_username, ["lux"]},
          {:follow, ["1", "2"]},
          {:unfollow, ["1", "2"]}
        ] do
      assert {:error, %Twitter.Error{kind: :missing_token}} = apply(Twitter, function, args)
    end
  end

  test "publishes a tweet through the Twitter v2 API" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/2/tweets"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer unit-token"]
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert Jason.decode!(body) == %{"text" => "Hello from Lux"}
      Req.Test.json(conn, %{"data" => %{"id" => "123", "text" => "Hello from Lux"}})
    end)

    assert {:ok, %{body: %{"data" => %{"id" => "123"}}}} =
             Twitter.create_tweet(%{text: "Hello from Lux"},
               token: "unit-token",
               plug: {Req.Test, __MODULE__}
             )
  end

  test "passes nested media and poll fields as JSON and quotes tweets" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert body(conn) == %{
               "text" => "Quote",
               "quote_tweet_id" => "12",
               "media" => %{"media_ids" => ["4"]},
               "poll" => %{"options" => ["yes", "no"]}
             }

      Req.Test.json(conn, %{data: %{id: "13"}})
    end)

    assert {:ok, _} =
             Twitter.quote_tweet(
               "12",
               %{text: "Quote", media: %{media_ids: ["4"]}, poll: %{options: ["yes", "no"]}},
               options()
             )
  end

  test "edits through POST /2/tweets with the documented previous_post_id" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "POST" and conn.request_path == "/2/tweets"

      assert body(conn) == %{
               "text" => "Corrected",
               "edit_options" => %{"previous_post_id" => "123"}
             }

      Req.Test.json(conn, %{data: %{id: "124"}})
    end)

    assert {:ok, _} = Twitter.edit_tweet("123", %{text: "Corrected"}, options())
  end

  for {function, args, method, path} <- [
        {:delete_tweet, ["123"], "DELETE", "/2/tweets/123"},
        {:get_tweet, ["123"], "GET", "/2/tweets/123"},
        {:get_user, ["456"], "GET", "/2/users/456"},
        {:user_by_username, ["lux"], "GET", "/2/users/by/username/lux"},
        {:me, [], "GET", "/2/users/me"},
        {:unfollow, ["456", "789"], "DELETE", "/2/users/456/following/789"}
      ] do
    test "#{function} uses the correct endpoint and HTTP method" do
      Req.Test.stub(__MODULE__, fn conn ->
        assert conn.method == unquote(method)
        assert conn.request_path == unquote(path)
        Req.Test.json(conn, %{data: %{id: "123"}})
      end)

      assert {:ok, _} = apply(Twitter, unquote(function), unquote(args) ++ [options()])
    end
  end

  test "follows a user with an explicit source and target" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "POST" and conn.request_path == "/2/users/456/following"
      assert body(conn) == %{"target_user_id" => "789"}
      Req.Test.json(conn, %{data: %{following: true}})
    end)

    assert {:ok, _} = Twitter.follow("456", "789", options())
  end

  test "chains thread replies and retains the original reply options" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert body(conn) == %{"text" => "First", "reply" => %{"in_reply_to_tweet_id" => "9"}}
      Req.Test.json(conn, %{data: %{id: "10"}})
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert body(conn) == %{
               "text" => "Second",
               "reply" => %{"in_reply_to_tweet_id" => "10", "exclude_reply_user_ids" => ["7"]}
             }

      Req.Test.json(conn, %{data: %{id: "11"}})
    end)

    Req.Test.expect(__MODULE__, fn conn ->
      assert body(conn) == %{"text" => "Third", "reply" => %{"in_reply_to_tweet_id" => "11"}}
      Req.Test.json(conn, %{data: %{id: "12"}})
    end)

    assert {:ok, [first, second, third]} =
             Twitter.create_thread(
               [
                 %{text: "First", reply: %{in_reply_to_tweet_id: "9"}},
                 %{"text" => "Second", "reply" => %{"exclude_reply_user_ids" => ["7"]}},
                 %{text: "Third"}
               ],
               options()
             )

    assert Enum.map([first, second, third], & &1.body["data"]["id"]) == ["10", "11", "12"]
    Req.Test.verify!(__MODULE__)
  end

  test "thread failure reports published IDs and never attempts subsequent tweets" do
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{data: %{id: "10"}}))
    Req.Test.expect(__MODULE__, &Req.Test.transport_error(&1, :timeout))

    assert {:error,
            {:thread_failed,
             %{failed_index: 1, completed: [completed], error: %Twitter.Error{kind: :transport}}}} =
             Twitter.create_thread(
               [%{text: "first"}, %{text: "second"}, %{text: "third"}],
               options()
             )

    assert completed.body["data"]["id"] == "10"
    Req.Test.verify!(__MODULE__)
  end

  test "validates the whole thread before publishing and rejects malformed success responses" do
    for tweets <- [[], nil, [%{text: "one"}, "two"], [%{text: "one"}, %{text: "two", reply: nil}]] do
      assert {:error, %Twitter.Error{kind: :invalid_thread}} =
               Twitter.create_thread(tweets, options())
    end

    Req.Test.stub(__MODULE__, &Req.Test.json(&1, %{data: %{}}))

    assert {:error,
            {:thread_failed,
             %{failed_index: 0, completed: [], error: %Twitter.Error{kind: :invalid_response}}}} =
             Twitter.create_thread([%{text: "one"}], options())
  end
end
