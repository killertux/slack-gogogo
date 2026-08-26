defmodule Mix.Tasks.SlackGoGoGo.Run do
  @moduledoc """
  Runs one workflow by name and prints a structured report.

      mix slack_go_go_go.run NAME [--dry-run] [--dir PATH]

  Loads the workflows fresh (so `--dir` works and file edits are picked up without a
  reload), then runs the named workflow under its per-workflow lock (an overlapping
  cron tick or a second run returns `:already_running`). `--dry-run` resolves
  templates but performs no Slack *writes*. All output is redacted.
  """

  use Mix.Task

  alias SlackGoGoGo.CLI
  alias SlackGoGoGo.Config
  alias SlackGoGoGo.Workflow.Runner

  @shortdoc "Run one workflow by name"

  @impl true
  def run(args) do
    {opts, params, _invalid} = OptionParser.parse(args, strict: [dry_run: :boolean, dir: :string])

    {:ok, _} = Application.ensure_all_started(:slack_go_go_go)

    name = parse_name!(params)
    workflows = load_workflows!(opts[:dir])
    run_workflow!(name, workflows, opts[:dry_run] || false)
  end

  defp parse_name!([name]), do: name

  defp parse_name!(_other),
    do: Mix.raise("usage: mix slack_go_go_go.run NAME [--dry-run]")

  defp load_workflows!(dir) do
    case Config.load(workflows_dir: dir) do
      {:ok, workflows} ->
        workflows

      {:error, errors} ->
        Mix.raise(CLI.redact(Config.format_errors(errors)))
    end
  end

  defp run_workflow!(name, workflows, dry_run) do
    case Map.fetch(workflows, name) do
      :error ->
        known = inspect(Map.keys(workflows))
        Mix.raise(CLI.redact("unknown workflow #{inspect(name)} (known: #{known})"))

      {:ok, wf} ->
        dispatch_result(name, Runner.run_locked(wf, dry_run: dry_run))
    end
  end

  defp dispatch_result(_name, {:ok, report}) do
    Mix.shell().info(CLI.redact(CLI.format_report(report)))
  end

  defp dispatch_result(name, {:error, :already_running}) do
    Mix.raise(CLI.redact("workflow #{name} is already running"))
  end

  defp dispatch_result(name, {:error, report}) do
    Mix.shell().info(CLI.redact(CLI.format_report(report)))
    Mix.raise(CLI.redact("workflow #{name} failed"))
  end
end
