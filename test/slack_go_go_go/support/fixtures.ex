defmodule SlackGoGoGo.Test.Fixtures do
  @moduledoc """
  Loads canned Slack payloads from `test/slack_go_go_go/support/fixtures/*.json`.
  """

  @doc "Loads and JSON-decodes a fixture by filename."
  @spec load!(String.t()) :: map()
  def load!(name) do
    path = Path.join([__DIR__, "fixtures", name])
    path |> File.read!() |> Jason.decode!()
  end
end
