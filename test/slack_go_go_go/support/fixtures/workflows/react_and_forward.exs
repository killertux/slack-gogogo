# A valid workflow — scenario 1: react to messages we authored/eyed, forward a
# summary to another channel.
import SlackGoGoGo.DSL

# channel id (name→id resolution is a later milestone)
src = "C0123456789"
dst = "C9876543210"

workflow "react-and-forward", schedule: "*/15 * * * *" do
  step(:fetch_my_recent, :slack_fetch_messages, channel: src, user: :me, limit: 20)

  filter(:only_eyed, has_reaction("eyes"))

  step(:tag_them, :slack_add_reaction, channel: src, reaction: "white_check_mark")

  step(:summarize, :slack_post_message,
    channel: dst,
    text: "Tagged {{ count }} messages with :white_check_mark:"
  )
end
