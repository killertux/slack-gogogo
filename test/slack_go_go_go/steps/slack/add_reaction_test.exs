defmodule SlackGoGoGo.Steps.Slack.AddReactionTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Steps.Slack.AddReaction
  alias SlackGoGoGo.Workflow.Context

  setup do
    FakeClient.respond(:reactions_add, {:ok, %{"ok" => true}})
    :ok
  end

  test "adds the reaction to every message and records the count" do
    ctx = Context.new(messages: [msg("1.0"), msg("2.0")])

    assert {:ok, ctx} = AddReaction.run(ctx, reaction: "thumbsup")
    assert ctx.results[:reactions_added] == 2
    assert ctx.results[:errors] == []

    assert FakeClient.calls(:reactions_add) == [
             %{"name" => "thumbsup", "channel" => "C1", "timestamp" => "1.0"},
             %{"name" => "thumbsup", "channel" => "C1", "timestamp" => "2.0"}
           ]
  end

  test "honours an explicit channel override" do
    ctx = Context.new(messages: [msg("1.0")])
    assert {:ok, _ctx} = AddReaction.run(ctx, reaction: "heart", channel: "C2")

    assert FakeClient.calls(:reactions_add) == [
             %{"name" => "heart", "channel" => "C2", "timestamp" => "1.0"}
           ]
  end

  test "dry_run logs the intended action and makes zero Slack calls" do
    ctx = Context.new(messages: [msg("1.0")], dry_run: true)

    log =
      capture_log(fn ->
        assert {:ok, ctx} = AddReaction.run(ctx, reaction: "thumbsup")
        assert ctx.results[:reactions_added] == 1
      end)

    assert log =~ "dry-run: would add :thumbsup: to C1/1.0"
    assert FakeClient.calls(:reactions_add) == []
  end

  test "collects per-message errors and keeps going" do
    FakeClient.respond(:reactions_add, {:error, {:no_reaction, :already_reacted}})
    ctx = Context.new(messages: [msg("1.0"), msg("2.0")])

    assert {:ok, ctx} = AddReaction.run(ctx, reaction: "eyes")
    assert ctx.results[:reactions_added] == 0
    assert length(ctx.results[:errors]) == 2

    assert Enum.any?(ctx.results[:errors], &(&1 == {"1.0", {:no_reaction, :already_reacted}}))
    assert Enum.any?(ctx.results[:errors], &(&1 == {"2.0", {:no_reaction, :already_reacted}}))
  end

  defp msg(ts), do: %Message{ts: ts, user: "U1", text: "hi", channel: "C1"}
end
