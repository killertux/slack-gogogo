# A valid, enabled workflow without a schedule — must NOT register a job.
import SlackGoGoGo.DSL

workflow "no_schedule" do
  step(:fetch, :slack_fetch_messages, channel: "C1")
end
