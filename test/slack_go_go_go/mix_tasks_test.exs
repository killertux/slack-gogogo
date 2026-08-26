defmodule SlackGoGoGo.MixTasksTest do
  # These smoke tests mutate global app config (`Application.put_env`) and restart
  # the booted Scheduler, so they must run synchronously with the shared tree.
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureIO

  alias SlackGoGoGo.Workflow.Quantum

  # Mix.Task.rerun/2 keys off the task *command name* (a string), not the module.
  @validate_task "slack_go_go_go.validate"
  @list_task "slack_go_go_go.list"
  @run_task "slack_go_go_go.run"

  @valid_dir Path.expand("support/fixtures/workflows", __DIR__)
  @invalid_dir Path.expand("support/fixtures/workflows_invalid", __DIR__)
  @cli_dir Path.expand("support/fixtures/cli", __DIR__)
  @cli_list_dir Path.expand("support/fixtures/cli_list", __DIR__)

  describe "mix slack_go_go_go.validate" do
    test "prints the loaded workflows for the valid fixtures dir" do
      output =
        capture_io(fn ->
          Mix.Task.rerun(@validate_task, ["--dir", @valid_dir])
        end)

      assert output =~ "OK: 2 workflow(s) loaded"
      assert output =~ "react-and-forward"
      assert output =~ "*/15 * * * *"
      assert output =~ "tag-missing-done"
      assert output =~ "0 * * * *"
    end

    test "raises listing every error for the invalid fixtures dir" do
      error =
        assert_raise Mix.Error, fn ->
          Mix.Task.rerun(@validate_task, ["--dir", @invalid_dir])
        end

      assert error.message =~ "workflow validation failed"
      assert error.message =~ "invalid_unknown_type.exs"
      assert error.message =~ "not_a_workflow.exs"
      assert error.message =~ "evaluation failed"
    end
  end

  describe "mix slack_go_go_go.list" do
    test "prints the scheduler snapshot (names, schedules, and scheduled jobs)" do
      original = Application.get_env(:slack_go_go_go, :workflows_dir)
      Application.put_env(:slack_go_go_go, :workflows_dir, @cli_list_dir)
      restart_scheduler!()

      on_exit(fn ->
        Application.put_env(:slack_go_go_go, :workflows_dir, original)
        restart_scheduler!()
        # The scheduler registers the job as `:"workflow__cli-scheduled"` (the
        # workflow name has a hyphen), so delete that exact atom.
        Quantum.delete_job(:"workflow__cli-scheduled")
      end)

      output =
        capture_io(fn ->
          Mix.Task.rerun(@list_task, [])
        end)

      assert output =~ "NAME"
      assert output =~ "SCHEDULE"
      assert output =~ "ENABLED"
      assert output =~ "cli-scheduled"
      assert output =~ "*/5 * * * *"
      assert output =~ "cli-periodic"
      # the schedule-less workflow renders "none"
      assert output =~ "none"
      assert output =~ "scheduled jobs: cli-scheduled"
    end
  end

  describe "mix slack_go_go_go.run" do
    test "runs the named workflow with --dry-run: prints a report and writes nothing" do
      FakeClient.respond(:conversations_history, {:ok, history_body()})

      output =
        capture_io(fn ->
          Mix.Task.rerun(@run_task, ["cli-demo", "--dry-run", "--dir", @cli_dir])
        end)

      assert output =~ "workflow: cli-demo"
      assert output =~ "status:   ok"
      assert output =~ "steps:"
      assert output =~ ":slack_fetch_messages"
      assert output =~ "results:"

      # The source read happens, but no Slack write does (dry-run).
      assert FakeClient.calls(:conversations_history) != []
      assert FakeClient.calls(:chat_post_message) == []
      assert FakeClient.calls(:reactions_add) == []
    end

    test "raises for an unknown workflow name" do
      assert_raise Mix.Error, ~r/unknown workflow/, fn ->
        Mix.Task.rerun(@run_task, ["nope", "--dir", @cli_dir])
      end
    end

    test "raises a Mix.Error when a step fails" do
      FakeClient.respond(:conversations_history, {:error, :boom})

      assert_raise Mix.Error, ~r/cli-demo failed/, fn ->
        Mix.Task.rerun(@run_task, ["cli-demo", "--dry-run", "--dir", @cli_dir])
      end
    end

    test "raises without a name argument" do
      assert_raise Mix.Error, ~r/usage: mix slack_go_go_go.run/, fn ->
        Mix.Task.rerun(@run_task, [])
      end
    end
  end

  # -- helpers -----------------------------------------------------------------

  defp restart_scheduler! do
    Supervisor.terminate_child(SlackGoGoGo.Supervisor, SlackGoGoGo.Workflow.Scheduler)
    Supervisor.restart_child(SlackGoGoGo.Supervisor, SlackGoGoGo.Workflow.Scheduler)
  end

  defp history_body do
    %{
      "messages" => [
        %{"ts" => "1.0", "user" => "U1", "text" => "hello", "reactions" => []}
      ],
      "has_more" => false
    }
  end
end
