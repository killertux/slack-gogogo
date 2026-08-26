# An enabled, scheduled workflow — `list` shows it and its job.
import SlackGoGoGo.DSL

workflow "cli-scheduled", schedule: "*/5 * * * *" do
  step(:fetch, :slack_fetch_messages, channel: "C1")
end
