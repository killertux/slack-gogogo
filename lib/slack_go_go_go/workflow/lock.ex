defmodule SlackGoGoGo.Workflow.Lock do
  @moduledoc """
  Per-workflow exclusion.

  `run_exclusive/2` runs `fun` under a *non-blocking* lock keyed by `name`. If another
  process already holds that `name`, it returns `{:error, :already_running}`
  immediately instead of queuing behind the holder.

  The lock is a public ETS set. Acquiring is an atomic `:ets.insert_new/2`, so two
  processes can never both win the same key; `run_exclusive/2` releases the key on a
  normal return *and* on a raise via `try/after`, and a key left behind by a dead
  holder is reclaimed by the next acquirer. Reclaim uses `:ets.match_delete/2` against
  the dead holder's exact pid, so two concurrent reclaimers of the same dead key can
  never both win (one deletes the stale row, the other finds nothing and reports
  `:already_running`).

  The table is owned by a single lazily-started, unlinked *keeper* process that lives
  for the lifetime of the VM. That keeps the lock table alive regardless of which
  caller first touches it, so a short-lived caller (a test process, a CLI invocation)
  can't silently drop the table and release every other holder's lock. No supervised
  child or `application.ex` change is required.

  ## Why not `:global`

  The plan sketched this with `:global.trans/2`. `:global` locks, however, only
  function on a *distributed* node — on `nonode@nohost` (how `mix test` and a default
  single-node bot run) both `:global.set_lock/1` and `:global.trans/2` behave as no-ops
  and never report contention. A public ETS try-lock provides the same non-blocking,
  crash-safe contract on a single node without supervision.
  """

  @table :slack_go_go_go_workflow_locks
  @keeper __MODULE__

  @doc """
  Runs `fun` under an exclusive per-`name` lock.

  Returns `{:ok, result}` where `result` is `fun`'s return value, or
  `{:error, :already_running}` when another process holds `name`. The lock is
  released when `fun` returns *or* raises.
  """
  @spec run_exclusive(term(), (-> term())) ::
          {:ok, term()} | {:error, :already_running}
  def run_exclusive(name, fun) when is_function(fun, 0) do
    case try_acquire(name) do
      :ok ->
        try do
          {:ok, fun.()}
        after
          release(name)
        end

      {:error, :already_running} = err ->
        err
    end
  end

  # -- acquire / release -------------------------------------------------------

  defp try_acquire(name) do
    table = ensure_table!()

    if :ets.insert_new(table, {name, self()}) do
      :ok
    else
      reclaim_if_stale(table, name)
    end
  end

  defp reclaim_if_stale(table, name) do
    case :ets.lookup(table, name) do
      [{^name, owner}] ->
        if Process.alive?(owner) do
          {:error, :already_running}
        else
          # A previous holder died without releasing. Remove *only its* entry —
          # never a fresh acquirer's — so concurrent reclaimers can't double-win.
          :ets.match_delete(table, {name, owner})
          try_acquire(name)
        end

      # The key was released between insert_new and lookup; retry.
      [] ->
        try_acquire(name)
    end
  end

  defp release(name) do
    :ets.delete(@table, name)
  rescue
    # The table was unavailable while the holder ran; the key is moot.
    ArgumentError -> :ok
  end

  # -- table lifetime ----------------------------------------------------------

  defp ensure_table! do
    case :ets.whereis(@table) do
      :undefined ->
        start_keeper()
        wait_for_table()

      _ ->
        @table
    end
  end

  # Start the unlinked keeper that owns the table, unless one is already running.
  defp start_keeper do
    case Process.whereis(@keeper) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        :erlang.spawn(fn -> keeper_loop() end)
        :ok
    end
  end

  defp keeper_loop do
    :ets.new(@table, [:named_table, :public, :set, {:read_concurrency, true}])
    Process.register(self(), @keeper)
    Process.sleep(:infinity)
  end

  defp wait_for_table(attempts \\ 100) do
    case :ets.whereis(@table) do
      :undefined when attempts > 0 ->
        Process.sleep(1)
        wait_for_table(attempts - 1)

      :undefined ->
        raise "could not start workflow lock table"

      _ ->
        @table
    end
  end
end
