defmodule SlackGoGoGo.Steps.Slack.PostMessageTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Steps.Slack.PostMessage
  alias SlackGoGoGo.Workflow.Context

  setup do
    FakeClient.respond(:chat_post_message, {:ok, %{"ok" => true, "ts" => "9.9"}})
    :ok
  end

  test "posts a message and records the ts and channel" do
    assert {:ok, ctx} = PostMessage.run(Context.new(), channel: "C1", text: "hello")
    assert ctx.results[:posted_ts] == "9.9"
    assert ctx.results[:posted_channel] == "C1"

    assert FakeClient.calls(:chat_post_message) == [%{"channel" => "C1", "text" => "hello"}]
  end

  test "dry_run logs the intended message and makes zero Slack calls" do
    ctx = Context.new(dry_run: true)

    log =
      capture_log(fn ->
        assert {:ok, ctx} = PostMessage.run(ctx, channel: "C1", text: "hello")
        assert ctx.results[:posted_channel] == "C1"
        refute Map.has_key?(ctx.results, :posted_ts)
      end)

    assert log =~ "dry-run: would post to C1: hello"
    assert FakeClient.calls(:chat_post_message) == []
  end

  test "records an error when the post fails" do
    FakeClient.respond(:chat_post_message, {:error, :cmessage})
    assert {:ok, ctx} = PostMessage.run(Context.new(), channel: "C1", text: "hello")
    assert [{"C1", :cmessage} | _] = ctx.results[:errors]
  end

  test "schemas require channel and text" do
    schema = PostMessage.schema()
    assert {:error, _} = NimbleOptions.validate([channel: "C1"], schema)
    assert {:ok, _} = NimbleOptions.validate([channel: "C1", text: "hi"], schema)
  end
end
