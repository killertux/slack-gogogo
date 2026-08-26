ExUnit.start()

# Point Req at Req.Test so tests can stub requests without hitting the network.
# Stubs are registered per-test under the `:req_stub` name (see client_test.exs).
Application.put_env(
  :slack_go_go_go,
  :slack,
  Application.get_env(:slack_go_go_go, :slack, [])
  |> Keyword.put(:plug, {Req.Test, :req_stub})
)
