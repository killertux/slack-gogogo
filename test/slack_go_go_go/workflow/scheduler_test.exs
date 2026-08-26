defmodule SlackGoGoGo.Workflow.SchedulerTest do
  use SlackGoGoGo.Test.ClientCase

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Workflow.Lock
  alias SlackGoGoGo.Workflow.{Quantum, Runner, Scheduler}

  @scheduler_dir Path.expand("../support/fixtures/scheduler", __DIR__)
  @invalid_dir Path.expand("../support/fixtures/workflows_invalid", __DIR__)
  @bad_schedule_dir Path.expand("../support/fixtures/scheduler_bad", __DIR__)

  test "registers a job only for enabled + scheduled workflows" do
    name = start_scheduler!(@scheduler_dir)

    assert %{workflows: workflows, jobs: jobs, errors: []} = Scheduler.status(name)

    assert Enum.sort(Map.keys(workflows)) == ["disabled", "no_schedule", "scheduled"]
    assert jobs == ["scheduled"]
  end

  test "the scheduled workflow is actually registered on Quantum; the others are not" do
    start_scheduler!(@scheduler_dir)
    on_exit(fn -> Quantum.delete_job(:workflow__scheduled) end)

    assert wait_until(fn -> Quantum.find_job(:workflow__scheduled) != nil end, 2_000)
    assert Quantum.find_job(:workflow__disabled) == nil
    assert Quantum.find_job(:workflow__no_schedule) == nil
  end

  test "run_now runs a workflow under the task supervisor and records Slack calls" do
    FakeClient.respond(:conversations_history, {:ok, history_body()})
    name = start_scheduler!(@scheduler_dir)

    task = Scheduler.run_now(name, "scheduled")
    assert {:ok, report} = Task.await(task, 2_000)

    assert report.status == :ok
    assert report.workflow == "scheduled"
    assert report.results[:count] == 1
    assert [%{"channel" => "C1", "oldest" => oldest}] = FakeClient.calls(:conversations_history)
    assert is_binary(oldest)
  end

  test "run_now returns :not_found for an unknown workflow" do
    name = start_scheduler!(@scheduler_dir)
    assert {:error, :not_found} = Scheduler.run_now(name, "unknown")
  end

  test "a bad config dir yields zero jobs and exposes each error" do
    log =
      capture_log(fn ->
        name = start_scheduler!(@invalid_dir)

        assert %{workflows: workflows, jobs: jobs, errors: errors} = Scheduler.status(name)
        assert workflows == %{}
        assert jobs == []
        assert length(errors) == 4
      end)

    # §8 criterion: "A bad workflow file logs its errors and yields zero jobs."
    assert log =~ "failed to load"
  end

  test "an unparseable schedule is logged and skipped, not silently dropped" do
    log =
      capture_log(fn ->
        name = start_scheduler!(@bad_schedule_dir)

        assert %{workflows: %{"bad_cron" => _}, jobs: [], errors: []} = Scheduler.status(name)
      end)

    assert log =~ "could not be parsed"
  end

  test "run_locked skips an overlapping run rather than duplicating it" do
    name = start_scheduler!(@scheduler_dir)
    wf = Map.fetch!(Scheduler.status(name).workflows, "scheduled")

    # Hold the per-workflow lock ourselves, then confirm run_locked reports contention.
    {:ok, _} =
      Lock.run_exclusive("scheduled", fn ->
        assert {:error, :already_running} = Runner.run_locked(wf, [])
      end)
  end

  defp start_scheduler!(dir) do
    name = :scheduler_test
    start_supervised!({Scheduler, [name: name, workflows_dir: dir]})
    name
  end

  defp wait_until(fun, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait(fun, deadline)
  end

  defp do_wait(fun, deadline) do
    cond do
      fun.() -> true
      System.monotonic_time(:millisecond) >= deadline -> false
      true -> Process.sleep(5) && do_wait(fun, deadline)
    end
  end

  defp history_body do
    %{
      "messages" => [%{"ts" => "1.0", "user" => "U1", "text" => "hello", "thread_ts" => nil}],
      "has_more" => false
    }
  end
end
