defmodule Lux.LLM.OpenRouterTest do
  use ExUnit.Case, async: true

  alias Lux.LLM.OpenRouter
  alias Lux.LLM.ResponseSignal
  alias Lux.Signal

  @moduletag :unit

  defmodule EchoPrism do
    use Lux.Prism,
      name: "Echo",
      input_schema: %{type: :object, properties: %{value: %{type: :string}}}

    def handler(%{"value" => "error"}, _), do: {:error, :tool_failed}
    def handler(%{"value" => value}, _), do: {:ok, %{echo: value}}
  end

  defmodule EchoBeam do
    use Lux.Beam,
      name: "Echo beam",
      input_schema: %{type: :object, properties: %{value: %{type: :string}}}

    sequence do
      step(:echo, EchoPrism, %{"value" => [:input, "value"]})
    end
  end

  defmodule EchoLens do
    # A local Lens implementation of the same view/focus protocol, without HTTP.
    def view do
      %Lux.Lens{
        module_name: "Lux.LLM.OpenRouterTest.EchoLens",
        description: "Local echo lens",
        schema: %{type: :object, properties: %{value: %{type: :string}}}
      }
    end

    def focus(params, _options \\ []), do: {:ok, %{echo: params["value"]}}
  end

  setup do
    Req.Test.verify_on_exit!()

    %{
      options: [
        api_key: "test-only-key",
        max_retries: 0,
        req_options: [plug: {Req.Test, __MODULE__}]
      ]
    }
  end

  defp completion(content \\ ~s({"answer":42}), extra \\ %{}) do
    Map.merge(
      %{
        "id" => "test-completion",
        "model" => "openai/gpt-4o-mini",
        "created" => 123,
        "provider" => "test-provider",
        "choices" => [%{"message" => %{"content" => content}, "finish_reason" => "stop"}],
        "usage" => %{"prompt_tokens" => 10, "completion_tokens" => 4, "cost" => 0.00001}
      },
      extra
    )
  end

  defp body(conn) do
    {:ok, encoded, _} = Plug.Conn.read_body(conn)
    Jason.decode!(encoded)
  end

  test "sends authenticated JSON and returns the existing signal format with costs", %{
    options: options
  } do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/api/v1/chat/completions"
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer test-only-key"]
      request = body(conn)
      assert request["model"] == "openrouter/auto"
      assert request["stream"] == false
      assert request["response_format"] == %{"type" => "json_object"}
      assert hd(request["messages"]) == %{"role" => "user", "content" => "hello"}
      refute Map.has_key?(request, "api_key")
      refute Map.has_key?(request, "max_retries")
      Req.Test.json(conn, completion())
    end)

    assert {:ok, %Signal{schema_id: ResponseSignal} = signal} =
             OpenRouter.call("hello", [], options)

    assert signal.payload.content == %{"answer" => 42}
    assert signal.metadata.usage["prompt_tokens"] == 10
    assert signal.metadata.cost == 0.00001
    assert signal.metadata.provider == "test-provider"
  end

  test "passes fallback, provider, cache and attribution options through unchanged", %{
    options: options
  } do
    provider = %{
      order: ["anthropic", "google"],
      allow_fallbacks: true,
      sort: "price",
      quantizations: ["fp16"],
      max_price: %{prompt: 1}
    }

    messages = [
      %{
        role: "system",
        content: [%{type: "text", text: "cached", cache_control: %{type: "ephemeral"}}]
      }
    ]

    Req.Test.expect(__MODULE__, fn conn ->
      request = body(conn)
      assert request["models"] == ["anthropic/claude-3.5-sonnet", "openai/gpt-4o-mini"]
      refute Map.has_key?(request, "model")
      assert request["provider"] == Jason.decode!(Jason.encode!(provider))

      assert hd(request["messages"])["content"] |> hd() |> Map.get("cache_control") == %{
               "type" => "ephemeral"
             }

      assert request["max_tokens"] == 80
      assert request["route"] == "fallback"
      assert request["transforms"] == ["middle-out"]
      assert Plug.Conn.get_req_header(conn, "http-referer") == ["https://example.org"]
      assert Plug.Conn.get_req_header(conn, "x-title") == ["Lux test"]
      Req.Test.json(conn, completion())
    end)

    assert {:ok, _} =
             OpenRouter.call(
               "hello",
               [],
               Keyword.merge(options,
                 models: ["anthropic/claude-3.5-sonnet", "openai/gpt-4o-mini"],
                 provider: provider,
                 messages: messages,
                 http_referer: "https://example.org",
                 app_title: "Lux test",
                 max_tokens: 80,
                 route: "fallback",
                 transforms: ["middle-out"]
               )
             )
  end

  test "accepts map options and plain text without losing content", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      request = body(conn)
      assert request["model"] == "google/gemini-2.0-flash-001"
      refute Map.has_key?(request, "response_format")
      Req.Test.json(conn, completion("hello, world"))
    end)

    config =
      Map.new(Keyword.merge(options, json_response: false, model: "google/gemini-2.0-flash-001"))

    assert {:ok, %{payload: %{content: "hello, world"}}} = OpenRouter.call("hello", [], config)
  end

  test "accepts Config structs and runtime model references", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      assert body(conn)["model"] == "openai/gpt-4o-mini"
      Req.Test.json(conn, completion())
    end)

    config =
      struct!(
        OpenRouter.Config,
        Keyword.put(
          options,
          :model,
          Lux.Config.runtime(:missing_config_for_test, [:model], "openai/gpt-4o-mini")
        )
      )

    assert {:ok, _} = OpenRouter.call("hello", [], config)
  end

  test "sends structured output schema", %{options: options} do
    schema = %{
      name: "answer",
      strict: true,
      schema: %{
        type: "object",
        properties: %{answer: %{type: "integer"}},
        required: ["answer"],
        additionalProperties: false
      }
    }

    Req.Test.expect(__MODULE__, fn conn ->
      assert body(conn)["response_format"] == %{
               "type" => "json_schema",
               "json_schema" => Jason.decode!(Jason.encode!(schema))
             }

      Req.Test.json(conn, completion())
    end)

    assert {:ok, _} = OpenRouter.call("hello", [], Keyword.put(options, :json_schema, schema))
  end

  test "executes offered tools in response order", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      [tool] = body(conn)["tools"]
      name = tool["function"]["name"]

      calls =
        Enum.map(["first", "second"], fn value ->
          %{
            "type" => "function",
            "function" => %{"name" => name, "arguments" => Jason.encode!(%{value: value})}
          }
        end)

      Req.Test.json(
        conn,
        completion(nil, %{
          "choices" => [
            %{
              "message" => %{"content" => nil, "tool_calls" => calls},
              "finish_reason" => "tool_calls"
            }
          ]
        })
      )
    end)

    assert {:ok, %{payload: %{tool_calls_results: [%{echo: "first"}, %{echo: "second"}]}}} =
             OpenRouter.call("echo", [EchoPrism], options)
  end

  test "does not execute a tool that was not offered", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      calls = [
        %{
          "function" => %{"name" => "System_cmd", "arguments" => ~s({"command":"do not execute"})}
        }
      ]

      Req.Test.json(
        conn,
        completion(nil, %{
          "choices" => [%{"message" => %{"tool_calls" => calls}, "finish_reason" => "tool_calls"}]
        })
      )
    end)

    assert {:error, :invalid_tool_call} = OpenRouter.call("hello", [], options)
  end

  for tool <- [EchoBeam, EchoLens] do
    test "executes #{inspect(tool)} through the Lux tool protocol", %{options: options} do
      Req.Test.expect(__MODULE__, fn conn ->
        [tool] = body(conn)["tools"]

        calls = [
          %{
            "function" => %{"name" => tool["function"]["name"], "arguments" => ~s({"value":"ok"})}
          }
        ]

        Req.Test.json(
          conn,
          completion(nil, %{
            "choices" => [
              %{"message" => %{"tool_calls" => calls}, "finish_reason" => "tool_calls"}
            ]
          })
        )
      end)

      assert {:ok, %{payload: %{tool_calls_results: [%{echo: "ok"}]}}} =
               OpenRouter.call("echo", [unquote(tool).view()], options)
    end
  end

  test "propagates beam errors without exposing its execution log", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      [tool] = body(conn)["tools"]

      calls = [
        %{
          "function" => %{
            "name" => tool["function"]["name"],
            "arguments" => ~s({"value":"error"})
          }
        }
      ]

      Req.Test.json(
        conn,
        completion(nil, %{
          "choices" => [%{"message" => %{"tool_calls" => calls}, "finish_reason" => "tool_calls"}]
        })
      )
    end)

    assert {:error, :tool_failed} = OpenRouter.call("echo", [EchoBeam], options)
  end

  test "malformed tool arguments return an error instead of raising", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      [tool] = body(conn)["tools"]

      calls = [
        %{"function" => %{"name" => tool["function"]["name"], "arguments" => "invalid json"}}
      ]

      Req.Test.json(
        conn,
        completion(nil, %{
          "choices" => [%{"message" => %{"tool_calls" => calls}, "finish_reason" => "tool_calls"}]
        })
      )
    end)

    assert {:error, :invalid_tool_call} = OpenRouter.call("hello", [EchoPrism.view()], options)
  end

  test "returns tool errors", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      [tool] = body(conn)["tools"]

      calls = [
        %{
          "function" => %{
            "name" => tool["function"]["name"],
            "arguments" => ~s({"value":"error"})
          }
        }
      ]

      Req.Test.json(
        conn,
        completion(nil, %{
          "choices" => [%{"message" => %{"tool_calls" => calls}, "finish_reason" => "tool_calls"}]
        })
      )
    end)

    assert {:error, :tool_failed} = OpenRouter.call("hello", [EchoPrism], options)
  end

  for status <- [400, 403, 404, 422, 429, 500, 503] do
    test "returns HTTP #{status} errors with provider details", %{options: options} do
      Req.Test.expect(__MODULE__, fn conn ->
        conn
        |> Plug.Conn.put_status(unquote(status))
        |> Req.Test.json(%{"error" => %{"message" => "provider error"}})
      end)

      assert {:error, {:api_error, unquote(status), %{"message" => "provider error"}}} =
               OpenRouter.call("hello", [], options)
    end
  end

  for {status, reason} <- [{401, :invalid_api_key}, {402, :insufficient_credits}] do
    test "does not retry HTTP #{status}", %{options: options} do
      Req.Test.expect(__MODULE__, fn conn ->
        conn
        |> Plug.Conn.put_status(unquote(status))
        |> Req.Test.json(%{"error" => %{"message" => "denied"}})
      end)

      assert {:error, unquote(reason)} =
               OpenRouter.call("hello", [], Keyword.put(options, :max_retries, 2))
    end
  end

  test "handles API errors returned with HTTP 200", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{"error" => %{"code" => 502, "message" => "upstream failure"}})
    end)

    assert {:error, {:api_error, 200, %{"code" => 502}}} = OpenRouter.call("hello", [], options)
  end

  test "handles transport failures", %{options: options} do
    Req.Test.expect(__MODULE__, &Req.Test.transport_error(&1, :timeout))

    assert {:error, {:transport_error, %Req.TransportError{reason: :timeout}}} =
             OpenRouter.call("hello", [], options)
  end

  for response <- [%{}, %{"choices" => []}, %{"choices" => [%{"message" => nil}]}] do
    test "rejects malformed response #{inspect(response)}", %{options: options} do
      Req.Test.expect(__MODULE__, &Req.Test.json(&1, unquote(Macro.escape(response))))
      assert {:error, {:invalid_response, :choices}} = OpenRouter.call("hello", [], options)
    end
  end

  test "reports malformed JSON output", %{options: options} do
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, completion("not JSON")))
    assert {:error, {:invalid_response, :json_content}} = OpenRouter.call("hello", [], options)
  end

  test "malformed usage does not raise while building metadata", %{options: options} do
    Req.Test.expect(
      __MODULE__,
      &Req.Test.json(&1, completion(~s({"ok":true}), %{"usage" => 123}))
    )

    assert {:error, {:invalid_response, :usage}} = OpenRouter.call("hello", [], options)
  end

  test "refuses invalid input before making an HTTP request", %{options: options} do
    assert {:error, :missing_api_key} =
             OpenRouter.call("hello", [], Keyword.put(options, :api_key, ""))

    assert {:error, {:invalid_options, :models}} =
             OpenRouter.call("hello", [], Keyword.put(options, :models, []))

    assert {:error, {:invalid_options, :max_retries}} =
             OpenRouter.call("hello", [], Keyword.put(options, :max_retries, -1))

    assert {:error, {:invalid_options, :prompt}} = OpenRouter.call(nil, [], options)
    assert {:error, :invalid_tools} = OpenRouter.call("hello", [NotAnActualTool], options)
  end

  test "discovers models without requiring a key", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "GET"
      assert conn.request_path == "/api/v1/models"
      assert Plug.Conn.get_req_header(conn, "authorization") == []

      Req.Test.json(conn, %{
        "data" => [%{"id" => "test/model", "pricing" => %{"prompt" => "0.000001"}}]
      })
    end)

    assert {:ok, [%{"id" => "test/model"}]} =
             OpenRouter.models(Keyword.put(options, :api_key, nil))
  end

  test "reads key quotas and remaining credit", %{options: options} do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/api/v1/key"
      Req.Test.json(conn, %{"data" => %{"usage" => 1.5, "limit" => 10, "limit_remaining" => 8.5}})
    end)

    assert {:ok, %{"limit_remaining" => 8.5}} = OpenRouter.key_info(options)
  end

  test "does not confuse an invalid metadata response with valid data", %{options: options} do
    Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{"wrong" => []}))
    assert {:error, {:invalid_response, :data}} = OpenRouter.models(options)
  end

  for {endpoint, data} <- [models: nil, models: %{}, key_info: []] do
    test "rejects #{endpoint} data with unexpected type #{inspect(data)}", %{options: options} do
      Req.Test.expect(__MODULE__, &Req.Test.json(&1, %{"data" => unquote(Macro.escape(data))}))
      assert {:error, {:invalid_response, :data}} = OpenRouter.unquote(endpoint)(options)
    end
  end

  test "reports actual model costs, retaining unknown costs as missing" do
    signals = [
      %Signal{
        payload: %{model: "a"},
        metadata: %{usage: %{"cost" => 0.1, "prompt_tokens" => 10, "completion_tokens" => 2}}
      },
      %Signal{payload: %{model: "b"}, metadata: %{usage: %{"cost" => 0.2, "prompt_tokens" => 4}}},
      %Signal{payload: %{model: "a"}, metadata: %{usage: nil}}
    ]

    report = OpenRouter.cost_report(signals)
    assert_in_delta report.cost, 0.3, 0.00000001
    assert report.missing_cost_count == 1

    assert report.by_model["a"] == %{
             cost: 0.1,
             requests: 2,
             prompt_tokens: 10,
             completion_tokens: 2
           }

    assert report.by_model["b"].prompt_tokens == 4
    assert OpenRouter.cost_report([]) == %{cost: 0, missing_cost_count: 0, by_model: %{}}
  end
end
