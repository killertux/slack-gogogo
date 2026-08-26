defmodule SlackGoGoGo.Workflow.Scheduler do
  @moduledoc """
  Loads workflows at boot and registers each enabled, scheduled one as a Quantum job.

  On `init/1` the scheduler loads the configured `:workflows_dir` through
  `SlackGoGoGo.Config.load/1`. Every workflow with `enabled: true` **and** a binary
  `schedule` gets a Quantum job whose task is `Runner.run_locked/2` offloaded onto a
  `Task.Supervisor`. Because the offloaded run reuses the M4 per-name `Lock`, a cron
  tick that overlaps an already-running workflow returns `{:error, :already_running}`
  instead of running it twice.

  A config that fails to load is **not** a crash loop: every `Config.Error` is logged
  at `:error` and the scheduler keeps an empty workflow map (exposing the errors via
  `errors/0`/`status/0`). M7's `mix …validate` is the pre-flight check.

  ## Options

    * `:workflows_dir` — directory of `.exs` workflow scripts (defaults to the
      `:workflows_dir` app config).
    * `:name` — GenServer registration (defaults to `#{inspect(__MODULE__)}`).
    * `:quantum` — the Quantum scheduler module to register jobs on (defaults to
      `SlackGoGoGo.Workflow.Quantum`); overridable for isolated tests.
    * `:task_sup` — the `Task.Supervisor` to run workflows on (defaults to
      `SlackGoGoGo.TaskSupervisor`).
  """

  use GenServer

  alias Crontab.CronExpression.Parser
  alias SlackGoGoGo.Config
  alias SlackGoGoGo.Config.Error
  alias SlackGoGoGo.Workflow.{Runner, Workflow}

  @default_name __MODULE__
  @quantum SlackGoGoGo.Workflow.Quantum
  @task_sup SlackGoGoGo.TaskSupervisor

  # -- start ---------------------------------------------------------------------

  @doc "Starts the scheduler (a `GenServer`). See `@moduledoc` for options."
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, @default_name))
  end

  @impl true
  def init(opts) do
    dir =
      Keyword.get(opts, :workflows_dir) ||
        Application.get_env(:slack_go_go_go, :workflows_dir)

    quantum = Keyword.get(opts, :quantum, @quantum)
    task_sup = Keyword.get(opts, :task_sup, @task_sup)

    case Config.load(workflows_dir: dir) do
      {:ok, workflows} ->
        jobs = register_jobs(workflows, quantum, task_sup)

        {:ok,
         %{
           workflows: workflows,
           errors: [],
           jobs: jobs,
           quantum: quantum,
           task_sup: task_sup,
           dir: dir
         }}

      {:error, errors} ->
        log_errors(errors)

        {:ok,
         %{
           workflows: %{},
           errors: errors,
           jobs: [],
           quantum: quantum,
           task_sup: task_sup,
           dir: dir
         }}
    end
  end

  # -- public API ----------------------------------------------------------------

  @doc """
  Returns a snapshot: `%{workflows: map, jobs: [workflow_name], errors: [Error.t()]}`.

  `jobs` lists the *workflow names* that now have a registered Quantum job.
  """
  @spec status(GenServer.server()) :: map()
  def status(server \\ @default_name), do: GenServer.call(server, :status)

  @doc "Returns the load errors (`[Config.Error.t()]`) from a failed boot, if any."
  @spec errors(GenServer.server()) :: [Error.t()]
  def errors(server \\ @default_name), do: GenServer.call(server, :errors)

  @doc """
  Runs one workflow by name, offloaded onto the task supervisor.

  The run is spawned with `Task.Supervisor.async_nolink/2` **in the calling process**
  (so the returned `%Task{}` is the caller's to `Task.await`), which keeps this
  deterministic for tests and CLI. Returns `{:error, :not_found}` for an unknown
  workflow. Reuses the per-workflow lock, so an overlapping run is skipped rather
  than repeated.
  """
  @spec run_now(GenServer.server(), String.t()) :: Task.t() | {:error, :not_found}
  def run_now(server \\ @default_name, name) do
    case GenServer.call(server, {:fetch_workflow, name}) do
      {:ok, %Workflow{} = wf, task_sup} ->
        Task.Supervisor.async_nolink(task_sup, fn -> Runner.run_locked(wf, []) end)

      {:error, :not_found} = err ->
        err
    end
  end

  @doc """
  Re-loads the workflows and re-registers their jobs (clearing previous jobs first).

  Returns `:ok` once the reload is complete.
  """
  @spec reload(GenServer.server()) :: :ok
  def reload(server \\ @default_name), do: GenServer.call(server, :reload, :infinity)

  # -- GenServer callbacks -------------------------------------------------------

  @impl true
  def handle_call(:status, _from, state) do
    {:reply, %{workflows: state.workflows, jobs: state.jobs, errors: state.errors}, state}
  end

  def handle_call(:errors, _from, state), do: {:reply, state.errors, state}

  def handle_call(
        {:fetch_workflow, name},
        _from,
        %{workflows: workflows, task_sup: task_sup} = state
      ) do
    case Map.get(workflows, name) do
      nil -> {:reply, {:error, :not_found}, state}
      %Workflow{} = wf -> {:reply, {:ok, wf, task_sup}, state}
    end
  end

  def handle_call(:reload, _from, state) do
    state = reload_jobs(state)
    {:reply, :ok, state}
  end

  # -- job registration ----------------------------------------------------------

  # Returns the workflow names that got a job registered.
  defp register_jobs(workflows, quantum, task_sup) do
    workflows
    |> Enum.filter(fn {_name, wf} -> enabled_and_scheduled?(wf) end)
    |> Enum.flat_map(fn {_name, wf} ->
      case build_job(quantum, wf, task_sup) do
        {:ok, job} ->
          quantum.add_job(job)
          [wf.name]

        {:skip, :invalid_schedule} ->
          log_invalid_schedule(wf)
          []
      end
    end)
  end

  defp build_job(quantum, wf, task_sup) do
    case Parser.parse(wf.schedule) do
      {:ok, cron} ->
        job =
          quantum.new_job(
            name: job_name(wf.name),
            schedule: cron,
            task: fn -> run_workflow(wf, task_sup) end
          )

        {:ok, job}

      {:error, _reason} ->
        {:skip, :invalid_schedule}
    end
  end

  defp log_invalid_schedule(%Workflow{name: name, schedule: schedule}) do
    require Logger

    Logger.warning(
      "workflow #{inspect(name)} has a schedule #{inspect(schedule)} that could not be parsed; " <>
        "no cron job was registered (fix the cron or set enabled: false to silence this)"
    )
  end

  defp reload_jobs(%{dir: dir} = state) do
    # Clear previously registered jobs first, so both the success and the error path
    # below never leave stale jobs firing that `status/0` no longer tracks.
    Enum.each(state.jobs, fn name -> state.quantum.delete_job(job_name(name)) end)

    case Config.load(workflows_dir: dir) do
      {:ok, workflows} ->
        jobs = register_jobs(workflows, state.quantum, state.task_sup)
        %{state | workflows: workflows, errors: [], jobs: jobs}

      {:error, errors} ->
        log_errors(errors)
        %{state | workflows: %{}, errors: errors, jobs: []}
    end
  end

  # -- execution -----------------------------------------------------------------

  # The cron-path run: offload to the supervisor, ignore the task result (the lock
  # guards overlap). A fast scheduler tick must never block on a slow workflow.
  defp run_workflow(wf, task_sup) do
    _task = Task.Supervisor.async_nolink(task_sup, fn -> Runner.run_locked(wf, []) end)
    :ok
  end

  # -- helpers -------------------------------------------------------------------

  defp enabled_and_scheduled?(%Workflow{enabled: true, schedule: schedule})
       when is_binary(schedule),
       do: true

  defp enabled_and_scheduled?(_wf), do: false

  # Quantum job names must be atoms; derive a stable one per workflow name. The
  # atom set is bounded by the (config-file-driven) workflow names.
  defp job_name(workflow_name), do: String.to_atom("workflow__" <> workflow_name)

  defp log_errors(errors), do: Enum.each(errors, &log_error/1)

  defp log_error(%Error{file: file, line: line, reason: reason}) do
    require Logger

    location =
      cond do
        is_binary(file) and is_integer(line) -> "#{file}:#{line}"
        is_binary(file) -> file
        true -> "unknown"
      end

    Logger.error("workflow #{location} failed to load: #{inspect(reason)}")
  end
end
