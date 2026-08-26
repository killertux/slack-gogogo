defmodule SlackGoGoGo.Steps.Filter do
  @moduledoc """
  `:filter` — keeps only the messages matching a rule.

  Pure over the context's current message set: builds the `env` via
  `SlackGoGoGo.Workflow.Step.build_env/1`, keeps messages for which
  `SlackGoGoGo.Rules.eval/3` returns true, and narrows `results[:count]`.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Rules.Rule
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++ [where: [type: {:struct, Rule}, required: true]]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    env = Step.build_env(ctx)
    kept = Enum.filter(ctx.messages, &Rules.eval(opts[:where], &1, env))
    {:ok, ctx |> Context.put_messages(kept) |> Context.put_result(:count, length(kept))}
  end
end
