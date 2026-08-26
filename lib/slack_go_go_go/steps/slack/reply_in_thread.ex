defmodule SlackGoGoGo.Steps.Slack.ReplyInThread do
  @moduledoc """
  `:slack_reply_in_thread` — posts a reply inside an existing thread.

  Best-effort. Records `results[:posted_ts]` and `results[:posted_channel]` on
  success; on failure records `results[:errors]`. In dry-run it logs the intended
  reply and makes no Slack call.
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
        thread_ts: [type: :string, required: true],
        text: [type: :string, required: true]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    channel = opts[:channel]
    thread_ts = opts[:thread_ts]
    text = opts[:text]

    case do_reply(ctx, channel, thread_ts, text) do
      {:ok, %{ts: ts}} ->
        {:ok,
         ctx
         |> Context.put_result(:posted_ts, ts)
         |> Context.put_result(:posted_channel, channel)}

      :ok ->
        {:ok, Context.put_result(ctx, :posted_channel, channel)}

      {:error, error} ->
        {:ok, Context.put_results(ctx, %{errors: [{channel, error}]})}
    end
  end

  defp do_reply(%Context{dry_run: true}, channel, thread_ts, text) do
    require Logger
    Logger.info("dry-run: would reply in #{channel}/#{thread_ts}: #{text}")
    :ok
  end

  defp do_reply(_ctx, channel, thread_ts, text),
    do: Api.post_message(channel, text, thread_ts: thread_ts)
end
