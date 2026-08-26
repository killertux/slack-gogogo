# Invalid: :slack_fetch_messages requires :channel, which is missing.
import SlackGoGoGo.DSL

workflow "invalid-options" do
  step(:fetch, :slack_fetch_messages)
end
