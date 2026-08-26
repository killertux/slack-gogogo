import Config

# Secrets — never committed. Validation via auth.test lands in M1.
config :slack_go_go_go, :slack,
  session_token: System.get_env("SLACK_SESSION_TOKEN"),
  session_cookie: System.get_env("SLACK_SESSION_COOKIE"),
  bot_token: System.get_env("SLACK_BOT_TOKEN")
