defmodule SlackGoGoGo.Steps.Slack.RemoveReactionTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Steps.Slack.RemoveReaction
  alias SlackGoGoGo.Workflow.Context

  setup do
    FakeClient.respond(:reactions_remove, {:ok, %{"ok" => true}})
    :ok
  end

  test "removes the reaction from every message and records the count" do
    ctx = Context.new(messages: [msg("1.0"), msg("2.0")])

    assert {:ok, ctx} = RemoveReaction.run(ctx, reaction: "thumbsup")
    assert ctx.results[:reactions_removed] == 2
    assert ctx.results[:errors] == []

    assert FakeClient.calls(:reactions_remove) == [
             %{"name" => "thumbsup", "channel" => "C1", "timestamp" => "1.0"},
             %{"name" => "thumbsup", "channel" => "C1", "timestamp" => "2.0"}
           ]
  end

  test "dry_run logs the intended action and makes zero Slack calls" do
    ctx = Context.new(messages: [msg("1.0")], dry_run: true)

    log =
      capture_log(fn ->
        assert {:ok, ctx} = RemoveReaction.run(ctx, reaction: "thumbsup")
        assert ctx.results[:reactions_removed] == 1
      end)

    assert log =~ "dry-run: would remove :thumbsup: from C1/1.0"
    assert FakeClient.calls(:reactions_remove) == []
  end

  test "collects per-message errors and keeps going" do
    FakeClient.respond(:reactions_remove, {:error, :gone})
    ctx = Context.new(messages: [msg("1.0")])

    assert {:ok, ctx} = RemoveReaction.run(ctx, reaction: "eyes")
    assert ctx.results[:reactions_removed] == 0
    assert [{"1.0", :gone} | _] = ctx.results[:errors]
  end

  defp msg(ts), do: %Message{ts: ts, user: "U1", text: "hi", channel: "C1"}
end
