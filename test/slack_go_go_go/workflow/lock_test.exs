defmodule SlackGoGoGo.Workflow.LockTest do
  use ExUnit.Case, async: false

  alias SlackGoGoGo.Workflow.Lock

  @table :slack_go_go_go_workflow_locks

  test "runs the function and returns its value" do
    assert {:ok, :done} = Lock.run_exclusive(:lock_test_1, fn -> :done end)
  end

  test "releases the lock after the function returns" do
    assert {:ok, :first} = Lock.run_exclusive(:lock_test_2, fn -> :first end)
    assert {:ok, :second} = Lock.run_exclusive(:lock_test_2, fn -> :second end)
  end

  test "returns :already_running while the same name is held" do
    parent = self()

    holder =
      spawn(fn ->
        Lock.run_exclusive(:lock_test_3, fn ->
          send(parent, :held)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :held, 1000
    assert {:error, :already_running} = Lock.run_exclusive(:lock_test_3, fn -> :nope end)

    # Clean up the forever-holding holder.
    ref = Process.monitor(holder)
    Process.exit(holder, :kill)
    assert_receive {:DOWN, ^ref, :process, ^holder, _}, 1000
  end

  test "different names do not contend" do
    parent = self()

    holder =
      spawn(fn ->
        Lock.run_exclusive(:lock_test_a, fn ->
          send(parent, :held_a)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :held_a, 1000
    # A different name acquires even though :lock_test_a is held.
    assert {:ok, :b_done} = Lock.run_exclusive(:lock_test_b, fn -> :b_done end)

    ref = Process.monitor(holder)
    Process.exit(holder, :kill)
    assert_receive {:DOWN, ^ref, :process, ^holder, _}, 1000
  end

  test "releases the lock even when the function raises" do
    assert_raise RuntimeError, "boom", fn ->
      Lock.run_exclusive(:lock_test_4, fn -> raise "boom" end)
    end

    # The after released the lock; a later call succeeds.
    assert {:ok, :next} = Lock.run_exclusive(:lock_test_4, fn -> :next end)
  end

  test "reclaims a key left behind by a dead holder" do
    parent = self()
    Lock.run_exclusive(:lock_test_5, fn -> :seed end)

    holder =
      spawn(fn ->
        Lock.run_exclusive(:lock_test_5, fn ->
          send(parent, :held_5)
          Process.sleep(:infinity)
        end)
      end)

    ref = Process.monitor(holder)
    assert_receive :held_5, 1000
    Process.exit(holder, :kill)

    # Wait deterministically for the holder to be dead, not a sleep.
    assert_receive {:DOWN, ^ref, :process, ^holder, _}, 1000

    # The dead holder's key is reclaimed, so the name can be acquired again.
    assert {:ok, :after_death} = Lock.run_exclusive(:lock_test_5, fn -> :after_death end)
  end

  test "concurrent reclaim of a freshly-dead key yields exactly one winner" do
    parent = self()
    Lock.run_exclusive(:reclaim_race, fn -> :seed end)

    # Leave a genuinely dead owner's key in the table.
    dead = spawn(fn -> :ok end)
    Process.sleep(5)
    :ets.insert(@table, {:reclaim_race, dead})

    n = 20

    for _ <- 1..n do
      spawn(fn ->
        result =
          Lock.run_exclusive(:reclaim_race, fn ->
            Process.sleep(400)
            :won
          end)

        send(parent, {:reclaim, result})
      end)
    end

    results =
      for _ <- 1..n do
        assert_receive {:reclaim, _}, 2000
      end

    outcomes =
      for {:reclaim, result} <- results do
        case result do
          {:ok, :won} -> :acquired
          {:error, :already_running} -> :busy
        end
      end

    # Exactly one process owns the lock; no concurrent reclaim can ever double-win.
    assert Enum.count(outcomes, &(&1 == :acquired)) == 1
    assert Enum.count(outcomes, &(&1 == :busy)) == n - 1
  end
end
