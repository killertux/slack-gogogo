defmodule SlackGoGoGo.Steps.Slack.FetchThreadRepliesTest do
  use SlackGoGoGo.Test.ClientCase

  alias SlackGoGoGo.Steps.Slack.FetchThreadReplies
  alias SlackGoGoGo.Workflow.Context

  setup do
    FakeClient.respond(:conversations_replies, {:ok, replies_body()})
    :ok
  end

  test "fetches replies, sets the message set and count" do
    assert {:ok, ctx} =
             FetchThreadReplies.run(Context.new(), channel: "C1", thread_ts: "1.0")

    assert length(ctx.messages) == 2
    assert ctx.results[:count] == 2

    assert FakeClient.calls(:conversations_replies) ==
             [%{"channel" => "C1", "ts" => "1.0"}]
  end

  test "halts the workflow when the thread cannot be fetched" do
    FakeClient.respond(:conversations_replies, {:error, :boom})

    assert {:error, :boom} =
             FetchThreadReplies.run(Context.new(), channel: "C1", thread_ts: "1.0")
  end

  test "rejects a missing thread_ts" do
    schema = FetchThreadReplies.schema()
    assert {:error, _} = NimbleOptions.validate([channel: "C1"], schema)
  end

  defp replies_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "root", "thread_ts" => "1.0"},
        %{"ts" => "2.0", "user" => "U2", "text" => "reply", "thread_ts" => "1.0"}
      ],
      "has_more" => false
    }
  end
end
