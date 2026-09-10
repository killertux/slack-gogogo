defmodule SlackGoGoGo.Workflow.StepTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Steps.Filter
  alias SlackGoGoGo.Steps.HttpRequest
  alias SlackGoGoGo.Steps.Log
  alias SlackGoGoGo.Steps.Slack.AddReaction
  alias SlackGoGoGo.Steps.Slack.FetchMessages
  alias SlackGoGoGo.Steps.Slack.FetchThreadReplies
  alias SlackGoGoGo.Steps.Slack.ForwardMessages
  alias SlackGoGoGo.Steps.Slack.PostMessage
  alias SlackGoGoGo.Steps.Slack.RemoveReaction
  alias SlackGoGoGo.Steps.Slack.ReplyInThread
  alias SlackGoGoGo.Steps.Transform
  alias SlackGoGoGo.Steps.TransformMessages
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  describe "types/0" do
    test "lists all twelve built-in step types" do
      assert Step.types() |> Enum.sort() ==
               [
                 :filter,
                 :http_request,
                 :log,
                 :slack_add_reaction,
                 :slack_fetch_messages,
                 :slack_fetch_thread_replies,
                 :slack_forward_messages,
                 :slack_post_message,
                 :slack_remove_reaction,
                 :slack_reply_in_thread,
                 :transform,
                 :transform_messages
               ]
    end
  end

  describe "resolve!/1" do
    test "maps each type to its implementing module" do
      assert Step.resolve!(:filter) == Filter
      assert Step.resolve!(:transform) == Transform
      assert Step.resolve!(:slack_fetch_messages) == FetchMessages

      assert Step.resolve!(:slack_fetch_thread_replies) == FetchThreadReplies

      assert Step.resolve!(:slack_add_reaction) == AddReaction
      assert Step.resolve!(:slack_remove_reaction) == RemoveReaction
      assert Step.resolve!(:slack_post_message) == PostMessage
      assert Step.resolve!(:slack_reply_in_thread) == ReplyInThread
      assert Step.resolve!(:slack_forward_messages) == ForwardMessages
      assert Step.resolve!(:http_request) == HttpRequest
      assert Step.resolve!(:log) == Log
      assert Step.resolve!(:transform_messages) == TransformMessages
    end

    test "raises on an unknown type" do
      assert_raise KeyError, fn -> Step.resolve!(:nope) end
    end
  end

  describe "common_options/0" do
    test "declares on_error with a :halt default" do
      assert Step.common_options() ==
               [on_error: [type: {:in, [:continue, :halt]}, default: :halt]]
    end
  end

  describe "build_env/1" do
    test "uses vars overrides when present" do
      now = DateTime.from_unix!(1_700_003_600)

      ctx =
        Context.new(
          vars: %{me: "U1", now: now, channels: %{"#general" => "C1"}},
          state: %{thread_roots: %{"t1" => :root}}
        )

      env = Step.build_env(ctx)
      assert env.me == "U1"
      assert env.now == now
      assert env.channels == %{"#general" => "C1"}
      assert env.thread_roots == %{"t1" => :root}
    end

    test "falls back to safe (nil) me and empty roots/channels when unset" do
      env = Step.build_env(Context.new(vars: %{now: DateTime.from_unix!(1_700_003_600)}))
      assert env.me == nil
      assert %DateTime{} = env.now
      assert env.thread_roots == %{}
      assert env.channels == %{}
    end
  end
end
