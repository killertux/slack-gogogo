defmodule Mix.Tasks.SlackGoGoGo.Start do
  @moduledoc """
  Boots the application and keeps the scheduler running in the foreground.

      mix slack_go_go_go.start

  Starts the full application tree (rate limiter, auth, task supervisor, state,
  Quantum, scheduler) and blocks so cron jobs keep firing. Equivalent to
  `mix run --no-halt`, but self-describing.
  """

  use Mix.Task

  alias SlackGoGoGo.CLI
  alias SlackGoGoGo.Workflow.Scheduler

  @shortdoc "Start the application and run the scheduler in the foreground"

  @impl true
  def run(_args) do
    {:ok, _} = Application.ensure_all_started(:slack_go_go_go)

    status = Scheduler.status()

    CLI.redact(
      "scheduler started — #{length(status.jobs)} job(s): #{Enum.join(status.jobs, ", ")}"
    )
    |> Mix.shell().info()

    Process.sleep(:infinity)
  end
end
