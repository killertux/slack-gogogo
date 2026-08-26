defmodule SlackGoGoGo.Steps.SchemaTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Steps.Filter
  alias SlackGoGoGo.Steps.HttpRequest
  alias SlackGoGoGo.Steps.Log
  alias SlackGoGoGo.Steps.Slack.AddReaction
  alias SlackGoGoGo.Steps.Slack.FetchMessages
  alias SlackGoGoGo.Steps.Slack.FetchThreadReplies
  alias SlackGoGoGo.Steps.Slack.PostMessage
  alias SlackGoGoGo.Steps.Slack.RemoveReaction
  alias SlackGoGoGo.Steps.Slack.ReplyInThread
  alias SlackGoGoGo.Steps.Transform
  alias SlackGoGoGo.Workflow.Step

  @rule Rules.has_reaction("eyes")

  test "every step schema includes the common on_error option with a :halt default" do
    for type <- Step.types() do
      schema = Step.resolve!(type).schema()
      assert Keyword.has_key?(schema, :on_error), "step #{type} is missing on_error"
      assert Keyword.fetch!(schema, :on_error)[:default] == :halt
    end
  end

  test "the common on_error accepts :continue and rejects unknown values" do
    assert {:ok, _} = NimbleOptions.validate([where: @rule, on_error: :continue], Filter.schema())
    assert {:error, _} = NimbleOptions.validate([where: @rule, on_error: :bogus], Filter.schema())
  end

  test "every step schema accepts its documented valid options" do
    assert {:ok, _} = NimbleOptions.validate([where: @rule], Filter.schema())

    assert {:ok, _} =
             NimbleOptions.validate([values: [count: :messages_count]], Transform.schema())

    assert {:ok, _} = NimbleOptions.validate([channel: "C1"], FetchMessages.schema())

    assert {:ok, _} =
             NimbleOptions.validate(
               [channel: "C1", thread_ts: "1.0"],
               FetchThreadReplies.schema()
             )

    assert {:ok, _} = NimbleOptions.validate([reaction: "eyes"], AddReaction.schema())
    assert {:ok, _} = NimbleOptions.validate([reaction: "eyes"], RemoveReaction.schema())
    assert {:ok, _} = NimbleOptions.validate([channel: "C1", text: "hi"], PostMessage.schema())

    assert {:ok, _} =
             NimbleOptions.validate(
               [channel: "C1", thread_ts: "1.0", text: "hi"],
               ReplyInThread.schema()
             )

    assert {:ok, _} =
             NimbleOptions.validate([method: :get, url: "https://x"], HttpRequest.schema())

    assert {:ok, _} = NimbleOptions.validate([message: "hi"], Log.schema())
  end

  test "every step schema rejects a missing required option" do
    assert {:error, _} = NimbleOptions.validate([], Filter.schema())
    assert {:error, _} = NimbleOptions.validate([], Transform.schema())
    assert {:error, _} = NimbleOptions.validate([], FetchMessages.schema())
    assert {:error, _} = NimbleOptions.validate([], FetchThreadReplies.schema())
    assert {:error, _} = NimbleOptions.validate([], AddReaction.schema())
    assert {:error, _} = NimbleOptions.validate([], RemoveReaction.schema())
    assert {:error, _} = NimbleOptions.validate([], PostMessage.schema())
    assert {:error, _} = NimbleOptions.validate([], ReplyInThread.schema())
    assert {:error, _} = NimbleOptions.validate([], HttpRequest.schema())
    assert {:error, _} = NimbleOptions.validate([], Log.schema())
  end
end
