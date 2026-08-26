# A valid but disabled workflow — must NOT register a job.
import SlackGoGoGo.DSL

workflow "disabled", enabled: false, schedule: "*/5 * * * *" do
  step(:fetch, :slack_fetch_messages, channel: "C1")
end
