defmodule SlackGoGoGo.Steps.Transform do
  @moduledoc """
  `:transform` — sets named results from expressions.

  `values` is a keyword list of `name => expr`, where `expr` is one of
  `:messages_count`, `:messages`, or a literal (stored as-is). Each entry becomes a
  key in `context.results`, so `:transform` can set `count`, `messages`, or any
  custom name for the M4 template.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++ [values: [type: :keyword_list, required: true]]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    ctx =
      Enum.reduce(opts[:values], ctx, fn {name, expr}, acc ->
        Context.put_result(acc, name, eval_expr(expr, ctx))
      end)

    {:ok, ctx}
  end

  defp eval_expr(:messages_count, %Context{} = ctx), do: length(ctx.messages)
  defp eval_expr(:messages, %Context{} = ctx), do: ctx.messages
  defp eval_expr(literal, _ctx), do: literal
end
