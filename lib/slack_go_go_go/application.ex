defmodule SlackGoGoGo.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      SlackGoGoGo.Slack.RateLimiter,
      SlackGoGoGo.Slack.Auth,
      {Task.Supervisor, name: SlackGoGoGo.TaskSupervisor},
      SlackGoGoGo.Workflow.State,
      SlackGoGoGo.Workflow.Quantum,
      SlackGoGoGo.Workflow.Scheduler
    ]

    opts = [strategy: :one_for_one, name: SlackGoGoGo.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
