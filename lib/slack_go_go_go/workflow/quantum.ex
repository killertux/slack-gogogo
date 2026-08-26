defmodule SlackGoGoGo.Workflow.Quantum do
  @moduledoc """
  The app's Quantum scheduler.

  This is the concrete `use Quantum` scheduler its name advertises: Quantum 3.x
  expects a dedicated module (per its `__using__` macro) rather than a bare
  `{Quantum, ...}` child spec, so this module exists to give
  `SlackGoGoGo.Workflow.Scheduler` a named scheduler to register cron jobs against.

  Jobs are registered **programmatically** by the scheduler at boot (from the loaded
  `%Workflow{}`s); the `jobs: []` config here keeps a fresh boot quiet.
  """

  use Quantum, otp_app: :slack_go_go_go
end
