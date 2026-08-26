defmodule SlackGoGoGo.Steps.Slack.AddReaction do
  @moduledoc """
  `:slack_add_reaction` — adds a reaction to every message the context carries.

  Best-effort: always returns `{:ok, ctx}`, recording the number of successful
  additions in `results[:reactions_added]` and per-item `{ts, error}` in
  `results[:errors]`. The target channel defaults to each message's own channel.
  Honours `context.dry_run` — in dry-run it logs the intended action and performs
  **no** Slack call.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Slack.Api
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++
      [
        reaction: [type: :string, required: true],
        channel: [type: :string]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    reaction = opts[:reaction]

    {ctx, added, errors} =
      Enum.reduce(ctx.messages, {ctx, 0, []}, fn msg, {acc, ok, errs} ->
        target = opts[:channel] || msg.channel

        case do_add(acc, reaction, target, msg.ts) do
          :ok -> {acc, ok + 1, errs}
          {:error, error} -> {acc, ok, [{msg.ts, error} | errs]}
        end
      end)

    {:ok, Context.put_results(ctx, %{reactions_added: added, errors: errors})}
  end

  defp do_add(%Context{dry_run: true}, reaction, channel, ts) do
    require Logger
    Logger.info("dry-run: would add :#{reaction}: to #{channel}/#{ts}")
    :ok
  end

  defp do_add(_ctx, reaction, channel, ts), do: Api.add_reaction(reaction, channel, ts)
end
