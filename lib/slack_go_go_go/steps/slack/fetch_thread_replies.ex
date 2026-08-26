defmodule SlackGoGoGo.Steps.Slack.FetchThreadReplies do
  @moduledoc """
  `:slack_fetch_thread_replies` — fetches the replies to a single thread.

  Pulls `conversations.replies` via `SlackGoGoGo.Slack.Api.replies/3` and replaces
  the context's message set with the thread's messages, setting `results[:count]`.
  An unfetchable thread halts the workflow (sources fail hard).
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
        max_pages: [type: :non_neg_integer]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    with {:ok, messages, _meta} <-
           Api.replies(opts[:channel], opts[:thread_ts], fetch_opts(opts)) do
      {:ok, ctx |> Context.put_messages(messages) |> Context.put_result(:count, length(messages))}
    end
  end

  defp fetch_opts(opts) do
    case opts[:max_pages] do
      nil -> []
      max_pages -> [max_pages: max_pages]
    end
  end
end
