# A minimal valid workflow the `run` CLI task exercises (dry-run: no Slack writes).
import SlackGoGoGo.DSL

workflow "cli-demo", schedule: "*/5 * * * *" do
  step(:fetch, :slack_fetch_messages, channel: "C1")
  step(:react, :slack_add_reaction, reaction: "white_check_mark", channel: "C1")
  step(:post, :slack_post_message, channel: "C1", text: "hi {{ count }}")
end
