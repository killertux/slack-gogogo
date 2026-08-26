# A valid, enabled, scheduled workflow — should register a Quantum job and be runnable.
import SlackGoGoGo.DSL

workflow "scheduled", schedule: "*/5 * * * *" do
  step(:fetch, :slack_fetch_messages, channel: "C1")
end
