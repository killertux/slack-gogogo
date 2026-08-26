defmodule SlackGoGoGo.Steps.Slack.FetchMessagesTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Steps.Slack.FetchMessages
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.State
  alias SlackGoGoGo.Workflow.Workflow

  setup do
    FakeClient.respond(:conversations_history, {:ok, history_body()})
    :ok
  end

  test "fetches history, sets the message set and count" do
    ctx = Context.new(vars: %{now: DateTime.from_unix!(1_700_000_000)})

    assert {:ok, ctx} = FetchMessages.run(ctx, channel: "C1")
    assert length(ctx.messages) == 2
    assert ctx.results[:count] == 2

    assert FakeClient.calls(:conversations_history) ==
             [%{"channel" => "C1", "oldest" => "1699956800"}]
  end

  test "passes limit and max_pages through to history" do
    ctx = Context.new(vars: %{now: DateTime.from_unix!(1_700_000_000)})

    assert {:ok, _ctx} =
             FetchMessages.run(ctx, channel: "C1", limit: 10, max_pages: 3)

    assert FakeClient.calls(:conversations_history) ==
             [%{"channel" => "C1", "limit" => 10, "oldest" => "1699956800"}]
  end

  test "filters by an explicit user id" do
    assert {:ok, ctx} = FetchMessages.run(Context.new(), channel: "C1", user: "U1")
    assert length(ctx.messages) == 1
    assert hd(ctx.messages).user == "U1"
    assert ctx.results[:count] == 1
  end

  test "resolves user: :me (unconfigured Auth acts as a no-op filter)" do
    # Auth is unconfigured in tests, so resolve_user(:me) is nil and no filtering happens.
    assert {:ok, ctx} = FetchMessages.run(Context.new(), channel: "C1", user: :me)
    assert length(ctx.messages) == 2
  end

  test "resolve_thread_roots: true batches replies and stores the roots" do
    # The 2.0 reply points at thread 1.0 (a root), which we also fetch back.
    FakeClient.respond(:conversations_replies, {:ok, reply_body()})

    assert {:ok, ctx} =
             FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

    assert Map.has_key?(ctx.state.thread_roots, "1.0")
    assert ctx.state.thread_roots["1.0"].ts == "1.0"

    # The root is fetched via conversations.replies with max_pages: 1.
    assert FakeClient.calls(:conversations_replies) == [%{"channel" => "C1", "ts" => "1.0"}]
  end

  describe "resolve_thread_roots edge cases" do
    test "skips a root whose fetch fails (logged, best-effort)" do
      FakeClient.respond(:conversations_replies, {:error, :not_found})

      log =
        capture_log(fn ->
          assert {:ok, ctx} =
                   FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

          assert ctx.state.thread_roots == %{}
        end)

      assert log =~ "could not fetch thread root"
    end

    test "an empty replies page stores no root" do
      FakeClient.respond(:conversations_replies, {:ok, %{"messages" => [], "has_more" => false}})

      assert {:ok, ctx} =
               FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

      assert ctx.state.thread_roots == %{}
    end

    test "empty history yields no roots and no reply fetches" do
      FakeClient.respond(:conversations_history, {:ok, %{"messages" => [], "has_more" => false}})

      assert {:ok, ctx} =
               FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

      assert ctx.messages == []
      assert ctx.results[:count] == 0
      assert ctx.state.thread_roots == %{}
      assert FakeClient.calls(:conversations_replies) == []
    end

    test "messages that are themselves roots (thread_ts == ts) are not re-fetched" do
      FakeClient.respond(:conversations_history, {:ok, roots_only_body()})

      assert {:ok, ctx} =
               FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

      assert ctx.state.thread_roots == %{}
      assert FakeClient.calls(:conversations_replies) == []
    end

    test "top-level messages (nil thread_ts) are not fetched" do
      FakeClient.respond(:conversations_history, {:ok, top_level_body()})

      assert {:ok, ctx} =
               FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

      assert ctx.state.thread_roots == %{}
      assert FakeClient.calls(:conversations_replies) == []
    end

    test "duplicate thread_ts is fetched once" do
      FakeClient.respond(:conversations_history, {:ok, dup_roots_body()})
      FakeClient.respond(:conversations_replies, {:ok, reply_body()})

      assert {:ok, ctx} =
               FetchMessages.run(Context.new(), channel: "C1", resolve_thread_roots: true)

      assert Map.has_key?(ctx.state.thread_roots, "1.0")
      assert FakeClient.calls(:conversations_replies) == [%{"channel" => "C1", "ts" => "1.0"}]
    end
  end

  test "halts the workflow when history cannot be fetched" do
    FakeClient.respond(:conversations_history, {:error, :boom})
    assert {:error, :boom} = FetchMessages.run(Context.new(), channel: "C1")
  end

  describe "since: :last_run cursor" do
    setup do
      # The advance path writes through to the (boot) State store; reset the shared
      # key so the "first run" case below sees an empty cursor, not a prior test's.
      State.reset("hermetic_wf")
      :ok
    end

    test "a seeded ctx.state cursor is sent as oldest (hermetic read)" do
      ctx =
        Context.new(workflow: Workflow.new(name: "hermetic_wf"), state: %{high_water_ts: "100.0"})

      assert {:ok, _ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run)

      assert FakeClient.calls(:conversations_history) ==
               [%{"channel" => "C1", "oldest" => "100.0"}]
    end

    test "explicit oldest/latest pass through" do
      assert {:ok, _ctx} =
               FetchMessages.run(Context.new(), channel: "C1", oldest: "50.0", latest: "60.0")

      assert FakeClient.calls(:conversations_history) ==
               [%{"channel" => "C1", "oldest" => "50.0", "latest" => "60.0"}]
    end

    test "within: overrides the default 12h window" do
      ctx = Context.new(vars: %{now: DateTime.from_unix!(1_700_000_000)})

      assert {:ok, _ctx} = FetchMessages.run(ctx, channel: "C1", within: "1h")

      assert FakeClient.calls(:conversations_history) ==
               [%{"channel" => "C1", "oldest" => "1699996400"}]
    end

    test "advances the cursor to the newest fetched ts after a last_run fetch" do
      ctx =
        Context.new(workflow: Workflow.new(name: "hermetic_wf"), state: %{high_water_ts: "1.0"})

      assert {:ok, ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run)
      # history_body() has ts 1.0 and 2.0; the cursor advances to the newest.
      assert ctx.state[:high_water_ts] == "2.0"
    end

    test "advances on the raw set even when the newest message fails the user filter" do
      FakeClient.respond(:conversations_history, {:ok, cursor_body()})

      # cursor_body() has ts 101.0 (U1) and 102.0 (U2); filtering for U1 drops 102.0.
      ctx =
        Context.new(
          workflow: Workflow.new(name: "hermetic_wf"),
          state: %{high_water_ts: "100.0"}
        )

      assert {:ok, ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run, user: "U1")

      # The cursor must advance to the newest *fetched* message (102.0), not the
      # newest *matching* one (101.0), so the window is not re-fetched forever.
      assert ctx.state[:high_water_ts] == "102.0"
      assert length(ctx.messages) == 1
    end

    test "advances even when no message matches the user filter (empty result)" do
      # cursor_body() has U1 and U2; filtering for an unknown user matches nothing.
      FakeClient.respond(:conversations_history, {:ok, cursor_body()})

      ctx =
        Context.new(
          workflow: Workflow.new(name: "hermetic_wf"),
          state: %{high_water_ts: "100.0"}
        )

      assert {:ok, ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run, user: "U3")

      assert ctx.state[:high_water_ts] == "102.0"
      assert ctx.messages == []
    end

    test "a nil cursor (first run) falls back to the default 12h window" do
      ctx =
        Context.new(
          workflow: Workflow.new(name: "hermetic_wf"),
          vars: %{now: DateTime.from_unix!(1_700_000_000)}
        )

      assert {:ok, _ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run)

      assert FakeClient.calls(:conversations_history) ==
               [%{"channel" => "C1", "oldest" => "1699956800"}]
    end

    test "does not advance the cursor when no messages are returned" do
      FakeClient.respond(:conversations_history, {:ok, %{"messages" => [], "has_more" => false}})

      ctx =
        Context.new(workflow: Workflow.new(name: "hermetic_wf"), state: %{high_water_ts: "100.0"})

      assert {:ok, ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run)
      assert ctx.state[:high_water_ts] == "100.0"
    end
  end

  describe "full cursor path via State" do
    setup do
      State.reset("integration_wf")
      on_exit(fn -> State.reset("integration_wf") end)
      :ok
    end

    test "fetches only messages newer than the stored cursor and advances it" do
      State.put_high_water("integration_wf", "100.0")
      FakeClient.respond(:conversations_history, {:ok, cursor_body()})
      ctx = Context.new(workflow: Workflow.new(name: "integration_wf"))

      assert {:ok, _ctx} = FetchMessages.run(ctx, channel: "C1", since: :last_run)

      # The oldest bound came from State and the cursor advanced to the newest message.
      assert [%{"channel" => "C1", "oldest" => "100.0"}] =
               FakeClient.calls(:conversations_history)

      assert State.high_water_ts("integration_wf") == "102.0"
      assert %DateTime{} = State.last_run_at("integration_wf")

      # A second run reads the advanced cursor back from State (oldest: "102.0"),
      # so already-processed messages are skipped at the API level.
      FakeClient.respond(:conversations_history, {:ok, %{"messages" => [], "has_more" => false}})
      ctx2 = Context.new(workflow: Workflow.new(name: "integration_wf"))

      assert {:ok, _ctx2} = FetchMessages.run(ctx2, channel: "C1", since: :last_run)

      assert FakeClient.calls(:conversations_history) |> List.last() ==
               %{"channel" => "C1", "oldest" => "102.0"}
    end
  end

  describe "schema/0" do
    test "accepts valid options" do
      schema = FetchMessages.schema()
      assert {:ok, _} = NimbleOptions.validate([channel: "C1"], schema)

      assert {:ok, _} =
               NimbleOptions.validate(
                 [channel: "C1", user: :me, resolve_thread_roots: true],
                 schema
               )

      assert {:ok, _} =
               NimbleOptions.validate(
                 [channel: "C1", since: :last_run, oldest: "1.0", latest: "2.0"],
                 schema
               )

      assert {:ok, _} = NimbleOptions.validate([channel: "C1", within: "24h"], schema)
    end

    test "rejects missing required channel and bad types" do
      schema = FetchMessages.schema()
      assert {:error, _} = NimbleOptions.validate([], schema)
      assert {:error, _} = NimbleOptions.validate([channel: 12], schema)
      assert {:error, _} = NimbleOptions.validate([channel: "C1", user: :bogus], schema)

      assert {:error, _} =
               NimbleOptions.validate([channel: "C1", resolve_thread_roots: "yes"], schema)

      assert {:error, _} = NimbleOptions.validate([channel: "C1", since: :daily], schema)
      assert {:error, _} = NimbleOptions.validate([channel: "C1", oldest: 12], schema)
      assert {:error, _} = NimbleOptions.validate([channel: "C1", within: 12], schema)
    end
  end

  defp history_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "root", "thread_ts" => "1.0"},
        %{"ts" => "2.0", "user" => "U2", "text" => "reply", "thread_ts" => "1.0"}
      ],
      "has_more" => false
    }
  end

  # Messages newer than a seeded cursor of "100.0" (used by the full State path test).
  defp cursor_body do
    %{
      "messages" => [
        %{"ts" => "101.0", "user" => "U1", "text" => "a", "thread_ts" => nil},
        %{"ts" => "102.0", "user" => "U2", "text" => "b", "thread_ts" => nil}
      ],
      "has_more" => false
    }
  end

  defp reply_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "root", "thread_ts" => "1.0"}
      ],
      "has_more" => false
    }
  end

  defp roots_only_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "a", "thread_ts" => "1.0"},
        %{"ts" => "2.0", "user" => "U2", "text" => "b", "thread_ts" => "2.0"}
      ],
      "has_more" => false
    }
  end

  defp top_level_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "a", "thread_ts" => nil},
        %{"ts" => "2.0", "user" => "U2", "text" => "b", "thread_ts" => nil}
      ],
      "has_more" => false
    }
  end

  defp dup_roots_body do
    %{
      "messages" => [
        %{"ts" => "2.0", "user" => "U2", "text" => "r1", "thread_ts" => "1.0"},
        %{"ts" => "3.0", "user" => "U3", "text" => "r2", "thread_ts" => "1.0"}
      ],
      "has_more" => false
    }
  end
end
