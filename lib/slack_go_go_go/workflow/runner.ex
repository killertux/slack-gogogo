defmodule SlackGoGoGo.Workflow.Runner.StepReport do
  @moduledoc """
  The outcome of a single step in a workflow run.
  """

  defstruct name: nil, type: nil, status: :ok, duration_ms: nil, error: nil

  @type t :: %__MODULE__{
          name: atom(),
          type: atom(),
          status: :ok | :error,
          duration_ms: non_neg_integer() | nil,
          error: term() | nil
        }
end

defmodule SlackGoGoGo.Workflow.Runner.Report do
  @moduledoc """
  The structured result of a `SlackGoGoGo.Workflow.Runner.run/2` call.
  """

  alias SlackGoGoGo.Workflow.Runner.StepReport

  defstruct workflow: nil,
            run_id: nil,
            status: :ok,
            started_at: nil,
            finished_at: nil,
            duration_ms: nil,
            steps: [],
            error: nil,
            results: %{},
            messages_count: 0

  @type t :: %__MODULE__{
          workflow: String.t() | nil,
          run_id: String.t() | nil,
          status: :ok | :error,
          started_at: DateTime.t() | nil,
          finished_at: DateTime.t() | nil,
          duration_ms: non_neg_integer() | nil,
          steps: [StepReport.t()],
          error: {atom(), term()} | nil,
          results: map(),
          messages_count: non_neg_integer()
        }
end

defmodule SlackGoGoGo.Workflow.Runner do
  @moduledoc """
  Executes a `%Workflow{}` end-to-end: reduces its steps in order, resolving `{{ }}`
  templates against the live context, applying fail-fast / `on_error: :continue`,
  timing each step, and returning a structured `%Report{}`.

  `run/2` is lock-free (tests and nested use); `run_locked/2` is the public entrypoint
  that guards a single workflow from running concurrently.
  """

  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Lock
  alias SlackGoGoGo.Workflow.Runner.Report
  alias SlackGoGoGo.Workflow.Runner.StepReport
  alias SlackGoGoGo.Workflow.Step
  alias SlackGoGoGo.Workflow.StepSpec
  alias SlackGoGoGo.Workflow.Template
  alias SlackGoGoGo.Workflow.Workflow

  @doc """
  Runs a workflow to completion (or until a step fails and halts).

  Returns `{:ok, %Report{status: :ok}}` normally, or `{:error, %Report{status: :error}}`
  when a step returns `{:error, _}` with `on_error: :halt` (the default).
  """
  @spec run(Workflow.t(), keyword()) :: {:ok, Report.t()} | {:error, Report.t()}
  def run(%Workflow{} = workflow, opts \\ []) do
    run_id = opts[:run_id] || Base.encode16(:crypto.strong_rand_bytes(8))

    ctx =
      Context.new(
        workflow: workflow,
        vars: Map.merge(workflow.vars, opts[:vars] || %{}),
        dry_run: opts[:dry_run] || false,
        run_id: run_id
      )

    started_at = DateTime.utc_now()
    started_ms = System.monotonic_time(:millisecond)

    {final_ctx, step_reports, halted} =
      Enum.reduce_while(workflow.steps, {ctx, [], nil}, fn spec, {acc, reports, _acc_halt} ->
        run_step(spec, acc, reports)
      end)

    build_report(workflow, run_id, started_at, started_ms, final_ctx, step_reports, halted)
  end

  defp run_step(%StepSpec{} = spec, acc, reports) do
    options = Template.resolve_options(spec.options, acc)
    module = Step.resolve!(spec.type)
    t0 = System.monotonic_time(:millisecond)

    case module.run(acc, options) do
      {:ok, acc2} ->
        report = %StepReport{
          name: spec.name,
          type: spec.type,
          status: :ok,
          duration_ms: System.monotonic_time(:millisecond) - t0
        }

        {:cont, {acc2, reports ++ [report], nil}}

      {:error, reason} ->
        on_error = Map.get(options, :on_error, :halt)

        report = %StepReport{
          name: spec.name,
          type: spec.type,
          status: :error,
          duration_ms: System.monotonic_time(:millisecond) - t0,
          error: reason
        }

        if on_error == :continue do
          {:cont, {acc, reports ++ [report], nil}}
        else
          {:halt, {acc, reports ++ [report], {spec.name, reason}}}
        end
    end
  end

  @doc """
  Runs a workflow under its per-name exclusion lock.

  Behaves like `run/2`, but returns `{:error, :already_running}` if the same workflow
  is already running (see `SlackGoGoGo.Workflow.Lock`).
  """
  @spec run_locked(Workflow.t(), keyword()) ::
          {:ok, Report.t()} | {:error, Report.t()} | {:error, :already_running}
  def run_locked(%Workflow{} = workflow, opts \\ []) do
    case Lock.run_exclusive(workflow.name, fn -> run(workflow, opts) end) do
      {:ok, result} -> result
      {:error, :already_running} = err -> err
    end
  end

  defp build_report(workflow, run_id, started_at, started_ms, ctx, step_reports, halted) do
    finished_ms = System.monotonic_time(:millisecond)

    report = %Report{
      workflow: workflow.name,
      run_id: run_id,
      status: if(is_nil(halted), do: :ok, else: :error),
      started_at: started_at,
      finished_at: DateTime.utc_now(),
      duration_ms: finished_ms - started_ms,
      steps: step_reports,
      error: halted,
      results: ctx.results,
      messages_count: length(ctx.messages)
    }

    log_summary(report)

    if is_nil(halted), do: {:ok, report}, else: {:error, report}
  end

  defp log_summary(%Report{} = report) do
    require Logger

    Logger.info(
      "workflow #{report.workflow} (#{report.run_id}) finished in #{report.duration_ms}ms " <>
        "status=#{report.status}"
    )
  end
end
