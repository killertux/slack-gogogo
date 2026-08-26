defmodule SlackGoGoGo.Steps.Log do
  @moduledoc """
  `:log` — writes a log message, then passes the context through unchanged.

  Always runs (it is not a Slack write), so `dry_run` does not suppress it.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++
      [
        message: [type: :string, required: true],
        level: [type: {:in, [:debug, :info, :warning, :error]}, default: :info]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    require Logger
    Logger.log(opts[:level] || :info, opts[:message])
    {:ok, ctx}
  end
end
