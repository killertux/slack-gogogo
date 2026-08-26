defmodule SlackGoGoGo.Steps.Slack.RemoveReaction do
  @moduledoc """
  `:slack_remove_reaction` — removes a reaction from every message the context
  carries.

  Best-effort, like `:slack_add_reaction`: always `{:ok, ctx}`, recording
  `results[:reactions_removed]` and `results[:errors]`. The target channel defaults
  to each message's own channel. In dry-run it logs the intended action and makes no
  Slack call.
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

    {ctx, removed, errors} =
      Enum.reduce(ctx.messages, {ctx, 0, []}, fn msg, {acc, ok, errs} ->
        target = opts[:channel] || msg.channel

        case do_remove(acc, reaction, target, msg.ts) do
          :ok -> {acc, ok + 1, errs}
          {:error, error} -> {acc, ok, [{msg.ts, error} | errs]}
        end
      end)

    {:ok, Context.put_results(ctx, %{reactions_removed: removed, errors: errors})}
  end

  defp do_remove(%Context{dry_run: true}, reaction, channel, ts) do
    require Logger
    Logger.info("dry-run: would remove :#{reaction}: from #{channel}/#{ts}")
    :ok
  end

  defp do_remove(_ctx, reaction, channel, ts), do: Api.remove_reaction(reaction, channel, ts)
end
