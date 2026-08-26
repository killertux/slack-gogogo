defmodule Mix.Tasks.SlackGoGoGo.Ping do
  @moduledoc """
  Prints the authenticated Slack user/team, redacting secrets.

      mix slack_go_go_go.ping

  Exits non-zero when unconfigured or when `auth.test` fails, so it can drive
  scripts and CI.
  """

  use Mix.Task

  alias SlackGoGoGo.CLI
  alias SlackGoGoGo.Slack.Auth

  @shortdoc "Print the authenticated Slack user and team"

  @impl true
  def run(_args) do
    {:ok, _} = CLI.ensure_started()

    case Auth.status() do
      :ok ->
        {:ok, info} = Auth.info()
        Mix.shell().info("mode: #{info.mode}")
        Mix.shell().info("user:  #{info.user}  (#{info.user_id})")
        Mix.shell().info("team:  #{info.team}  (#{info.team_id})")

      {:error, reason} ->
        Mix.shell().info("mode: error")
        Mix.shell().info("reason: #{format_reason(reason)}")
        Mix.shell().info(instructions())
        System.halt(1)

      :unconfigured ->
        Mix.shell().info("mode: unconfigured")
        Mix.shell().info(instructions())
        System.halt(1)
    end
  end

  defp format_reason(%{message: message}) when is_binary(message), do: message
  defp format_reason(other), do: inspect(other)

  defp instructions do
    """
    Slack credentials are missing or invalid.

    Obtain them from a signed-in Slack desktop/browser session, then either put them
    in `.env` (copy `.env.example` and fill in the values) or export them:

      SLACK_SESSION_TOKEN  (xoxc-... from localStorage.localConfig_v2.teams.*.token)
      SLACK_SESSION_COOKIE (xoxd-... the cookie literally named `d`)

    or, for a bot, set SLACK_BOT_TOKEN (xoxb-...). If a `xoxc` session token is
    rejected, try setting the base URL to https://api.slack.com/api/ via the
    `:slack_go_go_go, :slack, :base_url` config.

    Example (.env):
      cp .env.example .env   # then edit the two values

    or (export):
      export SLACK_SESSION_TOKEN="xoxc-..." \\
      export SLACK_SESSION_COOKIE="xoxd-..." \\
      mix slack_go_go_go.ping
    """
  end
end
