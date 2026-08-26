defmodule SlackGoGoGo.Workflow.StateTest do
  use ExUnit.Case, async: false

  alias SlackGoGoGo.Workflow.State

  describe "put/get" do
    setup do
      %{name: start_state!()}
    end

    test "an unknown workflow is :not_found", %{name: name} do
      assert State.get(name, "missing") == :not_found
      assert State.high_water_ts(name, "missing") == nil
      assert State.last_run_at(name, "missing") == nil
      assert State.processed?(name, "missing", "1.0") == false
    end

    test "put_high_water / high_water_ts round-trips", %{name: name} do
      assert :ok = State.put_high_water(name, "wf", "100.0")
      assert State.high_water_ts(name, "wf") == "100.0"

      assert {:ok, %{high_water_ts: "100.0", last_run_at: nil, processed: %MapSet{}} = state} =
               State.get(name, "wf")

      assert MapSet.size(state.processed) == 0
    end

    test "put_last_run_at / last_run_at round-trips", %{name: name} do
      dt = DateTime.utc_now()
      assert :ok = State.put_last_run_at(name, "wf", dt)
      assert State.last_run_at(name, "wf") == dt
    end

    test "mark_processed / processed? bookkeeping", %{name: name} do
      assert :ok = State.mark_processed(name, "wf", "1.0")
      assert :ok = State.mark_processed(name, "wf", "2.0")
      assert State.processed?(name, "wf", "1.0")
      assert State.processed?(name, "wf", "2.0")
      refute State.processed?(name, "wf", "3.0")
    end

    test "reset drops a workflow's state", %{name: name} do
      State.put_high_water(name, "wf", "100.0")
      State.mark_processed(name, "wf", "1.0")

      assert :ok = State.reset(name, "wf")
      assert State.get(name, "wf") == :not_found
      assert State.high_water_ts(name, "wf") == nil
    end
  end

  describe "dets survival" do
    test "state survives a restart via DETS" do
      dir = tmp_dir()
      path = Path.join(dir, "state.dets")
      name = :survival_state
      on_exit(fn -> File.rm_rf!(dir) end)

      # Write, then stop (terminate closes DETS).
      {:ok, pid1} = State.start_link(dets_path: path, name: name)
      State.put_high_water(name, "wf", "100.0")
      State.put_last_run_at(name, "wf", DateTime.utc_now())
      State.mark_processed(name, "wf", "1.0")
      GenServer.stop(pid1)

      # Restart on the same file, same name → DETS loads back into ETS.
      {:ok, pid2} = State.start_link(dets_path: path, name: name)
      assert State.high_water_ts(name, "wf") == "100.0"
      assert State.processed?(name, "wf", "1.0")
      assert {:ok, %{last_run_at: %DateTime{}, high_water_ts: "100.0"}} = State.get(name, "wf")
      GenServer.stop(pid2)
    end

    test "a fresh file starts empty and creates the DETS on disk" do
      dir = tmp_dir()
      path = Path.join(dir, "state.dets")
      name = :fresh_state
      on_exit(fn -> File.rm_rf!(dir) end)

      {:ok, pid} = State.start_link(dets_path: path, name: name)
      assert State.get(name, "wf") == :not_found

      # DETS file is written lazily on first insert; write one to confirm persistence.
      State.put_high_water(name, "wf", "1.0")
      assert File.exists?(path)
      GenServer.stop(pid)
    end

    test "an unopenable dets_path degrades to in-memory instead of crashing at boot" do
      # The parent dir does not exist, so DETS cannot create the file — the store
      # must still start (in-memory) rather than crash the supervisor tree.
      dir = tmp_dir()
      path = Path.join([dir, "missing", "state.dets"])
      name = :degrade_state
      on_exit(fn -> File.rm_rf!(dir) end)

      {:ok, pid} = State.start_link(dets_path: path, name: name)

      assert State.get(name, "wf") == :not_found
      assert State.high_water_ts(name, "wf") == nil
      assert :ok = State.put_high_water(name, "wf", "1.0")
      assert State.high_water_ts(name, "wf") == "1.0"
      GenServer.stop(pid)
    end
  end

  defp start_state! do
    dir = tmp_dir()
    name = :state_test
    start_supervised!({State, [dets_path: Path.join(dir, "state.dets"), name: name]})
    on_exit(fn -> File.rm_rf!(dir) end)
    name
  end

  defp tmp_dir do
    path =
      Path.join(System.tmp_dir!(), "slack_go_go_go_state_#{System.unique_integer([:positive])}")

    File.mkdir_p!(path)
    path
  end
end
