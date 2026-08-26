defmodule SlackGoGoGo.Test.FakeClient do
  @moduledoc """
  A scriptable `SlackGoGoGo.Slack.Client` for step/API tests.

  Backed by a named `Agent` so `Api` (which reads `Slack.client/0` per request) can
  be pointed at it via config. Tests configure canned responses per method
  (`respond/2`), read back the recorded `{method, params}` calls (`calls/1`), and
  clear state between tests (`reset!/0`). The default response is
  `{:ok, %{"ok" => true}}`.

  The Agent is started lazily (unlinked), so tests need no supervisor changes and it
  survives test-process exits.
  """

  @behaviour SlackGoGoGo.Slack.Client

  @default_response {:ok, %{"ok" => true}}

  @type response :: {:ok, map()} | {:error, term()}

  @doc "Starts the backing Agent against the current (per-test) config."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts \\ []) do
    Agent.start_link(fn -> new_state() end, name: __MODULE__)
  end

  @doc "Clears configured responses and recorded calls."
  @spec reset!() :: :ok
  def reset! do
    ensure_agent()
    Agent.update(__MODULE__, fn _ -> new_state() end)
    :ok
  end

  @doc "Sets the canned response for a method."
  @spec respond(atom(), response()) :: :ok
  def respond(method, response) do
    ensure_agent()

    Agent.update(__MODULE__, fn state ->
      %{state | responses: Map.put(state.responses, method, response)}
    end)

    :ok
  end

  @doc "Returns the params recorded for a method, in call order."
  @spec calls(atom()) :: [map()]
  def calls(method) do
    ensure_agent()

    Agent.get(__MODULE__, fn state ->
      for {m, params} <- state.calls, m == method, do: params
    end)
  end

  @doc "Returns every recorded call as `{method, params}`, in call order."
  @spec calls_all() :: [{atom(), map()}]
  def calls_all do
    ensure_agent()
    Agent.get(__MODULE__, fn state -> state.calls end)
  end

  @impl true
  def request(method, params) do
    ensure_agent()

    Agent.get_and_update(__MODULE__, fn state ->
      response = Map.get(state.responses, method, @default_response)
      {response, %{state | calls: state.calls ++ [{method, params}]}}
    end)
  end

  defp new_state, do: %{responses: %{}, calls: []}

  defp ensure_agent do
    case Process.whereis(__MODULE__) do
      nil -> Agent.start(fn -> new_state() end, name: __MODULE__)
      _pid -> :ok
    end
  end
end
