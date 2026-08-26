defmodule Mix.Tasks.SlackGoGoGo.List do
  @moduledoc """
  Lists the workflows the running scheduler knows about.

      mix slack_go_go_go.list

  Boots the application (which loads the configured `:workflows_dir` into the
  `Scheduler`) and prints its snapshot: a `NAME | SCHEDULE | ENABLED` table, the
  registered cron jobs, and any load errors (redacted).
  """

  use Mix.Task

  alias SlackGoGoGo.CLI
  alias SlackGoGoGo.Workflow.Scheduler

  @shortdoc "List loaded workflows, scheduled jobs, and load errors"

  @impl true
  def run(_args) do
    {:ok, _} = Application.ensure_all_started(:slack_go_go_go)

    status = Scheduler.status()
    Mix.shell().info(CLI.redact(CLI.format_status(status)))
  end
end
