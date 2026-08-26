defmodule SlackGoGoGo do
  @moduledoc """
  SlackGoGoGo is an OTP application that turns Slack conversations into
  scheduled, data-driven workflows.

  This module is the thin public face of the project — the real behaviour lives
  under the `SlackGoGoGo.*` namespace:

    * `SlackGoGoGo.Application` — the supervision tree (`:slack_go_go_go` app).
    * `SlackGoGoGo.Slack` — the Slack transport layer (M1).
    * `SlackGoGoGo.Rules` — the rule engine (M2).
    * `SlackGoGoGo.Steps` — the step framework (M3).
    * `SlackGoGoGo.Workflow` — workflow definitions and config (M4/M5).
  """
end
