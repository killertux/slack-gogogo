defmodule SlackGoGoGo.WorkflowsExamplesTest do
  # These smoke tests validate the *shipped* example workflows under `workflows/`,
  # so a future step/DSL change that breaks the documented examples is caught by the
  # suite. The run test mutates global app config / uses the FakeClient, so it is
  # synchronous (via `use SlackGoGoGo.Test.ClientCase`).
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureIO

  alias SlackGoGoGo.Config
  alias SlackGoGoGo.Workflow.Quantum
  alias SlackGoGoGo.Workflow.Scheduler

  @real_workflows_dir Path.expand("../../workflows", __DIR__)
  @run_task "slack_go_go_go.run"

  describe "the shipped example workflows" do
    test "both load and validate against the real workflows/ dir" do
      assert {:ok, workflows} = Config.load(workflows_dir: @real_workflows_dir)

      assert Enum.sort(Map.keys(workflows)) == ["react-and-forward", "tag-missing-done"]

      wf = workflows["react-and-forward"]
      assert wf.enabled == false
      assert wf.schedule == "*/15 * * * *"

      assert Enum.map(wf.steps, & &1.name) == [
               :fetch_my_recent,
               :only_eyed,
               :tag_them,
               :summarize
             ]

      wf2 = workflows["tag-missing-done"]
      assert wf2.enabled == false
      assert wf2.schedule == "0 * * * *"
      assert Enum.map(wf2.steps, & &1.name) == [:fetch_all, :needs_done, :mark_done]
    end

    test "scheduling does not register jobs while the examples are disabled" do
      original = Application.get_env(:slack_go_go_go, :workflows_dir)
      Application.put_env(:slack_go_go_go, :workflows_dir, @real_workflows_dir)
      restart_scheduler!()

      on_exit(fn ->
        Application.put_env(:slack_go_go_go, :workflows_dir, original)
        restart_scheduler!()
        Quantum.delete_job(:"workflow__react-and-forward")
        Quantum.delete_job(:"workflow__tag-missing-done")
      end)

      assert %{jobs: jobs} = Scheduler.status()
      assert jobs == []
    end
  end

  describe "mix slack_go_go_go.run (real example)" do
    test "react-and-forward --dry-run prints a report and writes nothing" do
      # One message, already :eyes:-tagged, so the filter keeps it and the summary
      # shows a non-zero count.
      FakeClient.respond(:conversations_history, {:ok, example_history_body()})

      output =
        capture_io(fn ->
          Mix.Task.rerun(@run_task, ["react-and-forward", "--dry-run"])
        end)

      assert output =~ "workflow: react-and-forward"
      assert output =~ "status:   ok"
      assert output =~ "steps:"
      assert output =~ ":slack_fetch_messages"
      assert output =~ ":filter"
      assert output =~ ":slack_add_reaction"
      assert output =~ ":slack_post_message"
      assert output =~ "results:"

      # The source read happens, but no Slack write does (dry-run).
      assert FakeClient.calls(:conversations_history) != []
      assert FakeClient.calls(:chat_post_message) == []
      assert FakeClient.calls(:reactions_add) == []
    end
  end

  # -- helpers -----------------------------------------------------------------

  defp restart_scheduler! do
    Supervisor.terminate_child(SlackGoGoGo.Supervisor, SlackGoGoGo.Workflow.Scheduler)
    Supervisor.restart_child(SlackGoGoGo.Supervisor, SlackGoGoGo.Workflow.Scheduler)
  end

  defp example_history_body do
    %{
      "messages" => [
        %{
          "ts" => "1.0",
          "user" => "U1",
          "text" => "hello",
          "reactions" => [%{"name" => "eyes", "count" => 1, "users" => ["U1"]}]
        }
      ],
      "has_more" => false
    }
  end
end
