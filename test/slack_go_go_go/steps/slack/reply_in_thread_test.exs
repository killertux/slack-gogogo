defmodule SlackGoGoGo.Steps.Slack.ReplyInThreadTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Steps.Slack.ReplyInThread
  alias SlackGoGoGo.Workflow.Context

  setup do
    FakeClient.respond(:chat_post_message, {:ok, %{"ok" => true, "ts" => "9.9"}})
    :ok
  end

  test "posts a reply and records the ts and channel" do
    assert {:ok, ctx} =
             ReplyInThread.run(Context.new(), channel: "C1", thread_ts: "1.0", text: "reply")

    assert ctx.results[:posted_ts] == "9.9"
    assert ctx.results[:posted_channel] == "C1"

    assert FakeClient.calls(:chat_post_message) == [
             %{"channel" => "C1", "text" => "reply", "thread_ts" => "1.0"}
           ]
  end

  test "dry_run logs the intended reply and makes zero Slack calls" do
    ctx = Context.new(dry_run: true)

    log =
      capture_log(fn ->
        assert {:ok, ctx} =
                 ReplyInThread.run(ctx, channel: "C1", thread_ts: "1.0", text: "reply")

        assert ctx.results[:posted_channel] == "C1"
        refute Map.has_key?(ctx.results, :posted_ts)
      end)

    assert log =~ "dry-run: would reply in C1/1.0: reply"
    assert FakeClient.calls(:chat_post_message) == []
  end

  test "records an error when the reply fails" do
    FakeClient.respond(:chat_post_message, {:error, :not_in_channel})

    assert {:ok, ctx} =
             ReplyInThread.run(Context.new(), channel: "C1", thread_ts: "1.0", text: "reply")

    assert [{"C1", :not_in_channel} | _] = ctx.results[:errors]
  end

  test "schemas require thread_ts and text" do
    schema = ReplyInThread.schema()
    assert {:error, _} = NimbleOptions.validate([channel: "C1", text: "hi"], schema)

    assert {:ok, _} =
             NimbleOptions.validate([channel: "C1", thread_ts: "1.0", text: "hi"], schema)
  end
end
