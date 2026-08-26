defmodule SlackGoGoGo.Workflow.RunnerTest do
  use SlackGoGoGo.Test.ClientCase

  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Workflow.Lock
  alias SlackGoGoGo.Workflow.Runner
  alias SlackGoGoGo.Workflow.Workflow

  @eyes Rules.has_reaction("eyes")

  test "scenario 1: react-and-forward runs end to end with a templated summary" do
    FakeClient.respond(:conversations_history, {:ok, history_body()})
    FakeClient.respond(:chat_post_message, {:ok, %{"ok" => true, "ts" => "3.0"}})

    wf =
      Workflow.new(
        name: "react-and-forward",
        steps: [
          Workflow.step(:fetch, :slack_fetch_messages, channel: "C1"),
          Workflow.step(:filter, :filter, where: @eyes),
          Workflow.step(:add, :slack_add_reaction, reaction: "white_check_mark", channel: "C1"),
          Workflow.step(:post, :slack_post_message,
            channel: "C1",
            text: "Tagged {{ count }} messages"
          )
        ]
      )

    assert {:ok, report} = Runner.run(wf)

    assert report.status == :ok
    assert report.workflow == "react-and-forward"
    assert report.messages_count == 1
    assert report.results[:count] == 1
    assert report.results[:reactions_added] == 1
    assert report.results[:posted_channel] == "C1"
    assert %DateTime{} = report.started_at
    assert %DateTime{} = report.finished_at
    assert is_integer(report.duration_ms) and report.duration_ms >= 0
    assert length(report.steps) == 4
    assert Enum.all?(report.steps, &(&1.status == :ok))
    assert Enum.all?(report.steps, &is_integer(&1.duration_ms))

    # The Slack calls happened in exactly this order.
    assert [
             {:conversations_history, %{"channel" => "C1", "oldest" => oldest}},
             {:reactions_add,
              %{"name" => "white_check_mark", "channel" => "C1", "timestamp" => "1.0"}},
             {:chat_post_message, %{"channel" => "C1", "text" => "Tagged 1 messages"}}
           ] = FakeClient.calls_all()

    assert is_binary(oldest)
  end

  test "scenario 2: tag-missing-done reacts only the reply lacking :done:" do
    FakeClient.respond(:conversations_history, {:ok, missing_done_history()})
    FakeClient.respond(:conversations_replies, {:ok, migration_root_body()})

    rule =
      Rules.all_of([Rules.thread_root_matches(~r/migration/i), Rules.missing_reaction("done")])

    wf =
      Workflow.new(
        name: "tag-missing-done",
        steps: [
          Workflow.step(:fetch, :slack_fetch_messages,
            channel: "C1",
            resolve_thread_roots: true
          ),
          Workflow.step(:filter, :filter, where: rule),
          Workflow.step(:add, :slack_add_reaction, reaction: "done", channel: "C1")
        ]
      )

    assert {:ok, report} = Runner.run(wf)

    # Only the reply without :done: is kept and reacted; the one with :done: is skipped.
    assert report.messages_count == 1
    assert report.results[:count] == 1
    assert report.results[:reactions_added] == 1

    assert FakeClient.calls(:conversations_replies) == [%{"channel" => "C1", "ts" => "1.0"}]

    assert FakeClient.calls(:reactions_add) == [
             %{"name" => "done", "channel" => "C1", "timestamp" => "3.0"}
           ]
  end

  test "halt: a failed source halts and later steps never run" do
    FakeClient.respond(:conversations_history, {:error, :boom})

    wf =
      Workflow.new(
        name: "error-halt",
        steps: [
          Workflow.step(:fetch, :slack_fetch_messages, channel: "C1"),
          Workflow.step(:post, :slack_post_message, channel: "C1", text: "never")
        ]
      )

    assert {:error, report} = Runner.run(wf)

    assert report.status == :error
    assert report.error == {:fetch, :boom}
    assert length(report.steps) == 1
    assert hd(report.steps).status == :error
    assert hd(report.steps).error == :boom
    assert FakeClient.calls(:chat_post_message) == []
  end

  test "on_error: :continue records the error but the run completes ok" do
    FakeClient.respond(:conversations_history, {:error, :boom})

    wf =
      Workflow.new(
        name: "continue",
        steps: [
          Workflow.step(:fetch, :slack_fetch_messages, channel: "C1", on_error: :continue),
          Workflow.step(:post, :slack_post_message, channel: "C1", text: "hello")
        ]
      )

    assert {:ok, report} = Runner.run(wf)

    assert report.status == :ok
    assert length(report.steps) == 2

    [fetch_report, post_report] = report.steps
    assert fetch_report.status == :error
    assert fetch_report.error == :boom
    assert post_report.status == :ok

    assert FakeClient.calls(:chat_post_message) == [%{"channel" => "C1", "text" => "hello"}]
  end

  test "dry_run: resolves templates but makes no Slack write calls" do
    FakeClient.respond(:conversations_history, {:ok, history_body()})

    wf =
      Workflow.new(
        name: "dry-run",
        steps: [
          Workflow.step(:fetch, :slack_fetch_messages, channel: "C1"),
          Workflow.step(:filter, :filter, where: @eyes),
          Workflow.step(:add, :slack_add_reaction, reaction: "check", channel: "C1"),
          Workflow.step(:post, :slack_post_message, channel: "C1", text: "hi {{ count }}")
        ]
      )

    assert {:ok, report} = Runner.run(wf, dry_run: true)

    # The source read still happens; the actions are logged, not sent.
    assert [%{"channel" => "C1", "oldest" => oldest}] = FakeClient.calls(:conversations_history)
    assert is_binary(oldest)
    assert FakeClient.calls(:reactions_add) == []
    assert FakeClient.calls(:chat_post_message) == []
    assert report.results[:reactions_added] == 1
  end

  test "run_locked/2 runs the workflow when not contended" do
    FakeClient.respond(:conversations_history, {:ok, history_body()})

    wf =
      Workflow.new(
        name: "locked-run",
        steps: [Workflow.step(:fetch, :slack_fetch_messages, channel: "C1")]
      )

    assert {:ok, report} = Runner.run_locked(wf, [])
    assert report.status == :ok
    assert report.messages_count == 2
  end

  test "run_locked/2 returns :already_running while the same workflow runs" do
    parent = self()
    wf = Workflow.new(name: "serial", steps: [])

    spawn(fn ->
      Lock.run_exclusive(wf.name, fn ->
        send(parent, :locked)
        Process.sleep(400)
        :ok
      end)
    end)

    assert_receive :locked, 1000
    assert {:error, :already_running} = Runner.run_locked(wf, [])
  end

  # -- fixture bodies --------------------------------------------------------

  defp history_body do
    %{
      "messages" => [
        %{
          "ts" => "1.0",
          "user" => "U1",
          "text" => "root",
          "thread_ts" => "1.0",
          "reactions" => [%{"name" => "eyes", "count" => 1, "users" => ["U1"]}]
        },
        %{
          "ts" => "2.0",
          "user" => "U2",
          "text" => "reply",
          "thread_ts" => "1.0",
          "reactions" => []
        }
      ],
      "has_more" => false
    }
  end

  defp missing_done_history do
    %{
      "messages" => [
        %{
          "ts" => "2.0",
          "user" => "U2",
          "text" => "ping",
          "thread_ts" => "1.0",
          "reactions" => [%{"name" => "done", "count" => 1, "users" => ["U9"]}]
        },
        %{
          "ts" => "3.0",
          "user" => "U3",
          "text" => "bump",
          "thread_ts" => "1.0",
          "reactions" => []
        }
      ],
      "has_more" => false
    }
  end

  defp migration_root_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "migration is planned", "thread_ts" => "1.0"}
      ],
      "has_more" => false
    }
  end
end
