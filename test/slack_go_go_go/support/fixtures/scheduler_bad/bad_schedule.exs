# An otherwise-valid workflow whose cron string is unparseable — the scheduler must
# log a warning and register no job, not silently drop it.
import SlackGoGoGo.DSL

workflow "bad_cron", schedule: "not a valid cron" do
  step(:fetch, :slack_fetch_messages, channel: "C1")
end
