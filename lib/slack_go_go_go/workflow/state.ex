defmodule SlackGoGoGo.Workflow.State do
  @moduledoc """
  Per-workflow cursor / dedup store backed by ETS (fast reads) and DETS (survival).

  The `State` is a `GenServer` that owns a **named public ETS table** used for every
  read and a **DETS file** used for durability. Each write goes to ETS **and** DETS
  (write-through), so reads are served in-memory while the disk copy survives a
  restart. `init/1` loads DETS → ETS on boot (so a restarted bot picks up where it
  left off) and `terminate/2` closes DETS cleanly.

  The value stored per workflow name is:

      %{
        last_run_at: DateTime.t() | nil,   # informational
        high_water_ts: String.t() | nil,   # newest processed message ts (the cursor)
        processed: MapSet.t()              # exact per-message dedup (M9 consumer)
      }

  DETS table names are derived from the GenServer registration name so multiple
  `State` instances (e.g. a boot instance plus a test instance) can coexist in one
  VM without clashing.
  """

  use GenServer

  @table_prefix :slack_go_go_go_state_ets
  @dets_prefix :slack_go_go_go_state_dets

  @default_name __MODULE__
  @default_dets_path "state.dets"

  # -- start / lifecycle ---------------------------------------------------------

  @doc """
  Starts the state store.

  ## Options

    * `:dets_path` — path of the DETS file. Defaults to the `:state` app config's
      `:dets_path` (see `config/config.exs`), falling back to `"#{@default_dets_path}"`.

    * `:name` — the GenServer registration name. Defaults to `#{inspect(@default_name)}`.
      Pass a distinct name (plus its own DETS path) in tests to run isolated stores.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, @default_name))
  end

  @impl true
  def init(opts) do
    dets_path =
      Keyword.get(opts, :dets_path) ||
        Application.get_env(:slack_go_go_go, :state, [])[:dets_path] ||
        @default_dets_path

    name = Keyword.get(opts, :name, @default_name)
    ets = :ets.new(ets_table_name(name), [:set, :public, :named_table, {:read_concurrency, true}])
    dets = open_dets(dets_table_name(name), dets_path)

    # Load the disk copy into ETS (the DETS file may be empty on first boot). When
    # DETS is unavailable we degrade to an in-memory-only store (`dets: nil`).
    if dets != nil, do: :dets.to_ets(dets, ets)

    {:ok, %{dets: dets, ets: ets, dets_path: dets_path}}
  end

  @impl true
  def terminate(_reason, %{dets: dets}) do
    if dets != nil, do: :dets.close(dets)
    :ok
  end

  # -- public API ----------------------------------------------------------------

  @doc "Returns `{:ok, state_map}` for a workflow name, or `:not_found`."
  @spec get(GenServer.server(), String.t()) :: {:ok, map()} | :not_found
  def get(server \\ @default_name, name), do: GenServer.call(server, {:get, name})

  @doc "Returns the high-water `ts` cursor for a workflow, or `nil`."
  @spec high_water_ts(GenServer.server(), String.t()) :: String.t() | nil
  def high_water_ts(server \\ @default_name, name) do
    GenServer.call(server, {:high_water_ts, name})
  end

  @doc "Stores the high-water `ts` cursor for a workflow."
  @spec put_high_water(GenServer.server(), String.t(), String.t()) :: :ok
  def put_high_water(server \\ @default_name, name, ts) do
    GenServer.call(server, {:put_high_water, name, ts})
  end

  @doc "Returns the informational `last_run_at` for a workflow, or `nil`."
  @spec last_run_at(GenServer.server(), String.t()) :: DateTime.t() | nil
  def last_run_at(server \\ @default_name, name) do
    GenServer.call(server, {:last_run_at, name})
  end

  @doc "Stores the informational `last_run_at` for a workflow."
  @spec put_last_run_at(GenServer.server(), String.t(), DateTime.t()) :: :ok
  def put_last_run_at(server \\ @default_name, name, dt) do
    GenServer.call(server, {:put_last_run_at, name, dt})
  end

  @doc "Records that a message `ts` has been processed (exact dedup bookkeeping)."
  @spec mark_processed(GenServer.server(), String.t(), String.t()) :: :ok
  def mark_processed(server \\ @default_name, name, ts) do
    GenServer.call(server, {:mark_processed, name, ts})
  end

  @doc "Returns whether a message `ts` has already been processed."
  @spec processed?(GenServer.server(), String.t(), String.t()) :: boolean()
  def processed?(server \\ @default_name, name, ts) do
    GenServer.call(server, {:processed?, name, ts})
  end

  @doc "Drops all stored state for a workflow name (test helper)."
  @spec reset(GenServer.server(), String.t()) :: :ok
  def reset(server \\ @default_name, name) do
    GenServer.call(server, {:reset, name})
  end

  # -- GenServer callbacks -------------------------------------------------------

  @impl true
  def handle_call({:get, name}, _from, %{ets: ets} = state) do
    case :ets.lookup(ets, name) do
      [{^name, value}] -> {:reply, {:ok, value}, state}
      [] -> {:reply, :not_found, state}
    end
  end

  def handle_call({:high_water_ts, name}, _from, %{ets: ets} = state) do
    {:reply, fetch_field(ets, name, :high_water_ts, nil), state}
  end

  def handle_call({:last_run_at, name}, _from, %{ets: ets} = state) do
    {:reply, fetch_field(ets, name, :last_run_at, nil), state}
  end

  def handle_call({:processed?, name, ts}, _from, %{ets: ets} = state) do
    reply =
      case :ets.lookup(ets, name) do
        [{^name, value}] -> MapSet.member?(value.processed, ts)
        [] -> false
      end

    {:reply, reply, state}
  end

  def handle_call({:put_high_water, name, ts}, _from, state) do
    {:reply, :ok, update_workflow(state, name, &Map.put(&1, :high_water_ts, ts))}
  end

  def handle_call({:put_last_run_at, name, dt}, _from, state) do
    {:reply, :ok, update_workflow(state, name, &Map.put(&1, :last_run_at, dt))}
  end

  def handle_call({:mark_processed, name, ts}, _from, state) do
    {:reply, :ok, update_workflow(state, name, &mark_processed_field(&1, ts))}
  end

  def handle_call({:reset, name}, _from, %{ets: ets, dets: dets} = state) do
    :ets.delete(ets, name)
    delete_from_dets(dets, name)
    {:reply, :ok, state}
  end

  # -- helpers -------------------------------------------------------------------

  defp fetch_field(ets, name, field, default) do
    case :ets.lookup(ets, name) do
      [{^name, value}] -> Map.get(value, field)
      [] -> default
    end
  end

  defp update_workflow(%{ets: ets, dets: dets} = state, name, fun) do
    value =
      case :ets.lookup(ets, name) do
        [{^name, current}] -> fun.(current)
        [] -> fun.(default_workflow())
      end

    # Write-through: ETS first (the read path), then DETS (the disk copy). When DETS
    # is unavailable (in-memory fallback), the ETS write is the whole store.
    :ets.insert(ets, {name, value})
    put_to_dets(dets, name, value)
    state
  end

  defp put_to_dets(nil, _name, _value), do: :ok
  defp put_to_dets(dets, name, value), do: :dets.insert(dets, {name, value})

  defp delete_from_dets(nil, _name), do: :ok
  defp delete_from_dets(dets, name), do: :dets.delete(dets, name)

  defp mark_processed_field(map, ts) do
    Map.update!(map, :processed, fn set -> MapSet.put(set, ts) end)
  end

  defp default_workflow do
    %{last_run_at: nil, high_water_ts: nil, processed: MapSet.new()}
  end

  defp ets_table_name(name), do: :"#{@table_prefix}_#{register_key(name)}"
  defp dets_table_name(name), do: :"#{@dets_prefix}_#{register_key(name)}"

  # Registration names are atoms in the common case (and the only way we use it);
  # a pid (anonymous `start_link`) gets a unique, stable naming too. Table names
  # must be DETS/ETS-safe, so any character outside `[A-Za-z0-9_]` is dropped.
  defp register_key(name) when is_atom(name), do: name |> Atom.to_string() |> sanitize()

  defp register_key(name) when is_pid(name),
    do: "pid_" <> Integer.to_string(:erlang.unique_integer([:positive]))

  defp register_key(name), do: name |> inspect() |> sanitize()

  defp sanitize(string), do: String.replace(string, ~r/[^A-Za-z0-9_]/, "_")

  # Returns a DETS table reference, or `nil` when the file cannot be opened at all
  # (in which case the store degrades to in-memory only — the bot must not crash-loop
  # on a bad/corrupt `dets_path`).
  defp open_dets(dets_name, dets_path) do
    # `:dets.open_file/2` expects the `:file` as a *charlist*, not an Elixir string.
    file = String.to_charlist(dets_path)

    case :dets.open_file(dets_name, file: file) do
      {:ok, dets} ->
        dets

      {:error, reason} ->
        # A corrupt / half-written DETS file must not brick the bot at boot: drop
        # the stale file and try once more; a second failure degrades to in-memory.
        require Logger
        Logger.warning("could not open state DETS #{dets_path} (#{inspect(reason)}); recreating")
        _ = File.rm(dets_path)

        case :dets.open_file(dets_name, file: file) do
          {:ok, dets} ->
            dets

          {:error, reason2} ->
            Logger.error(
              "could not recreate state DETS #{dets_path} (#{inspect(reason2)}); " <>
                "state is in-memory only"
            )

            nil
        end
    end
  end
end
