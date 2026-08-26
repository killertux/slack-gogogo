defmodule SlackGoGoGo.Steps.Slack.ForwardMessages do
  @moduledoc """
  `:slack_forward_messages` — posts each message's exact text to a destination channel.

  Iterates the context's current message set (e.g. after a `:filter` and any reaction
  steps), posting each message's `text` verbatim to `channel`. Best-effort: always
  returns `{:ok, ctx}`, recording the forwarded count in `results[:forwarded]` and
  per-item `{ts, error}` failures in `results[:errors]`. An optional `prefix` is
  prepended to every forwarded message. Messages with no (or empty) text are skipped.
  In dry-run it logs the intended posts and makes no Slack call.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Slack.Api
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++
      [
        channel: [type: :string, required: true],
        prefix: [type: :string]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    channel = opts[:channel]
    prefix = opts[:prefix] || ""

    to_forward = Enum.filter(ctx.messages, &forwardable?/1)

    {ctx, forwarded, errors} =
      Enum.reduce(to_forward, {ctx, 0, []}, fn msg, {acc, ok, errs} ->
        case do_forward(acc, channel, prefix <> msg.text) do
          :ok -> {acc, ok + 1, errs}
          {:error, error} -> {acc, ok, [{msg.ts, error} | errs]}
        end
      end)

    {:ok, Context.put_results(ctx, %{forwarded: forwarded, errors: errors})}
  end

  defp forwardable?(%{text: text}) when is_binary(text) and text != "", do: true
  defp forwardable?(_msg), do: false

  defp do_forward(%Context{dry_run: true}, channel, text) do
    require Logger
    Logger.info("dry-run: would forward to #{channel}: #{text}")
    :ok
  end

  defp do_forward(_ctx, channel, text) do
    case Api.post_message(channel, text) do
      {:ok, _resp} -> :ok
      {:error, error} -> {:error, error}
    end
  end
end
