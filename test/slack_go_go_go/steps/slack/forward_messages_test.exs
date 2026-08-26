defmodule SlackGoGoGo.Steps.Slack.ForwardMessagesTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Steps.Slack.ForwardMessages
  alias SlackGoGoGo.Workflow.Context

  setup do
    FakeClient.respond(:chat_post_message, {:ok, %{"ok" => true, "ts" => "9.0"}})
    :ok
  end

  test "posts each message's exact text to the destination channel" do
    ctx = Context.new(messages: [msg("1.0", "hello world"), msg("2.0", "second")])

    assert {:ok, ctx} = ForwardMessages.run(ctx, channel: "C2")
    assert ctx.results[:forwarded] == 2
    assert ctx.results[:errors] == []

    assert FakeClient.calls(:chat_post_message) == [
             %{"channel" => "C2", "text" => "hello world"},
             %{"channel" => "C2", "text" => "second"}
           ]
  end

  test "prepends an optional prefix" do
    ctx = Context.new(messages: [msg("1.0", "hi")])
    assert {:ok, _ctx} = ForwardMessages.run(ctx, channel: "C2", prefix: "FWD: ")

    assert FakeClient.calls(:chat_post_message) == [%{"channel" => "C2", "text" => "FWD: hi"}]
  end

  test "skips messages with no (or empty) text" do
    ctx =
      Context.new(
        messages: [
          msg("1.0", "keep"),
          %Message{ts: "2.0", user: "U1", channel: "C1", text: nil},
          %Message{ts: "3.0", user: "U1", channel: "C1", text: ""}
        ]
      )

    assert {:ok, ctx} = ForwardMessages.run(ctx, channel: "C2")
    assert ctx.results[:forwarded] == 1
    assert FakeClient.calls(:chat_post_message) == [%{"channel" => "C2", "text" => "keep"}]
  end

  test "dry_run logs the intended posts and makes zero Slack calls" do
    ctx = Context.new(messages: [msg("1.0", "hi")], dry_run: true)

    log =
      capture_log(fn ->
        assert {:ok, ctx} = ForwardMessages.run(ctx, channel: "C2")
        assert ctx.results[:forwarded] == 1
      end)

    assert log =~ "dry-run: would forward to C2: hi"
    assert FakeClient.calls(:chat_post_message) == []
  end

  test "collects per-message errors and keeps going" do
    FakeClient.respond(:chat_post_message, {:error, :channel_not_found})
    ctx = Context.new(messages: [msg("1.0", "a"), msg("2.0", "b")])

    assert {:ok, ctx} = ForwardMessages.run(ctx, channel: "C2")
    assert ctx.results[:forwarded] == 0

    assert Enum.sort(ctx.results[:errors]) == [
             {"1.0", :channel_not_found},
             {"2.0", :channel_not_found}
           ]
  end

  defp msg(ts, text), do: %Message{ts: ts, user: "U1", text: text, channel: "C1"}
end
