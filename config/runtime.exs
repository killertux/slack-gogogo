import Config
import Dotenvy

# Load `.env` (and `.env.#{config_env()}`) when present, so secrets can live in a
# file instead of the shell environment. Already-exported env vars take precedence —
# the file only fills in missing values. Missing files are skipped.
source!([".env", ".env.#{config_env()}"],
  require_files: false,
  side_effect: fn vars ->
    Enum.each(vars, fn {key, value} ->
      if System.get_env(key) == nil, do: System.put_env(key, value)
    end)
  end
)

# Secrets — never committed. Validation via auth.test lands in M1.
config :slack_go_go_go, :slack,
  session_token: System.get_env("SLACK_SESSION_TOKEN"),
  session_cookie: System.get_env("SLACK_SESSION_COOKIE"),
  bot_token: System.get_env("SLACK_BOT_TOKEN")
