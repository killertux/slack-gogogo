# An enabled workflow without a schedule — loaded by `list`, no job registered.
import SlackGoGoGo.DSL

workflow "cli-periodic" do
  step(:fetch, :slack_fetch_messages, channel: "C2")
end
