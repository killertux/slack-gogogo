defmodule SlackGoGoGo.Test.ClientCase do
  @moduledoc """
  `use SlackGoGoGo.Test.ClientCase` for step/API tests that talk to Slack.

  Points `SlackGoGoGo.Slack.client/0` at `SlackGoGoGo.Test.FakeClient` for the test,
  resets recorded calls, and restores the original config on exit. Tests must stay
  synchronous (no `async: true`) because this mutates global application config.
  """

  defmacro __using__(_opts) do
    quote do
      use ExUnit.Case
      alias SlackGoGoGo.Test.FakeClient

      setup do
        original = Application.get_env(:slack_go_go_go, :slack, [])
        Application.put_env(:slack_go_go_go, :slack, Keyword.put(original, :client, FakeClient))
        FakeClient.reset!()

        on_exit(fn ->
          Application.put_env(:slack_go_go_go, :slack, original)
        end)

        :ok
      end
    end
  end
end
