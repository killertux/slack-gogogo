import Config

config :slack_go_go_go,
  workflows_dir: Path.expand("../workflows", __DIR__)

# State store: the DETS file that persists per-workflow cursors across restarts.
# cwd-relative default (overridable per `start_link/1` in tests, or here in prod).
config :slack_go_go_go, :state, dets_path: "state.dets"

# Quantum: jobs are registered programmatically by `Workflow.Scheduler` at boot, so
# keep the configured job list empty.
config :slack_go_go_go, SlackGoGoGo.Workflow.Quantum, jobs: [], debug_logging: false

# Slack client knobs (non-secret). Secrets are read from ENV in runtime.exs.
config :slack_go_go_go, :slack,
  base_url: "https://slack.com/api/",
  timeout: 15_000,
  max_retries: 3,
  rate: 1.0,
  burst: 3,
  max_pages: 50

# env-specific overrides, if added later:
# import_config "#{config_env()}.exs"
