defmodule SlackGoGoGo.Steps.Slack.PostMessage do
  @moduledoc """
  `:slack_post_message` — posts a single message to a channel.

  Best-effort. Records `results[:posted_ts]` and `results[:posted_channel]` on
  success; on failure records `results[:errors]` (`[{channel, error}]`). In dry-run
  it logs the intended message and makes no Slack call.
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
        text: [type: :string, required: true]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    channel = opts[:channel]
    text = opts[:text]

    case do_post(ctx, channel, text) do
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

  defp do_post(%Context{dry_run: true}, channel, text) do
    require Logger
    Logger.info("dry-run: would post to #{channel}: #{text}")
    :ok
  end

  defp do_post(_ctx, channel, text), do: Api.post_message(channel, text)
end
