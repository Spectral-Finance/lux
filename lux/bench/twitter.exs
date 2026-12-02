# Local CPU/transport overhead only; no network requests, credentials, or X quota.
# Run from lux/: mix run --no-start bench/twitter.exs
Application.ensure_all_started(:req)

alias Lux.Integrations.Twitter
alias Lux.Integrations.Twitter.{OAuth, RateLimit}

Req.Test.stub(TwitterBenchmark, fn conn ->
  Req.Test.json(conn, %{data: %{id: "123", text: "Benchmark"}})
end)

iterations = 1_000

IO.puts(
  "Elixir #{System.version()}, OTP #{System.otp_release()}, #{:erlang.system_info(:system_architecture)}"
)

IO.puts("#{iterations} samples per operation; local Req.Test transport, no network latency")

cases = [
  {"OAuth S256 authorization session",
   fn ->
     {:ok, _} = OAuth.authorization_url("benchmark-client", "https://example.test/callback")
   end},
  {"Tweet create with mocked HTTP",
   fn ->
     {:ok, _} =
       Twitter.create_tweet(%{text: "Benchmark"},
         token: "benchmark-fixture",
         plug: {Req.Test, TwitterBenchmark}
       )
   end},
  {"Quota header parsing",
   fn ->
     RateLimit.from_headers(
       %{
         "x-rate-limit-limit" => ["100"],
         "x-rate-limit-remaining" => ["0"],
         "x-rate-limit-reset" => ["105"]
       },
       100
     )
   end}
]

for {label, operation} <- cases do
  for _ <- 1..100, do: operation.()

  samples =
    for _ <- 1..iterations do
      {microseconds, _} = :timer.tc(operation)
      microseconds
    end

  sorted = Enum.sort(samples)

  IO.puts(
    "#{label}: mean=#{Float.round(Enum.sum(samples) / iterations, 2)}us " <>
      "p50=#{Enum.at(sorted, 499)}us p95=#{Enum.at(sorted, 949)}us"
  )
end
