# react-and-forward: re-react to my recent messages and forward a summary.
#
# Scenario 1. This re-adds :white_check_mark: to my recent messages that already
# carry :eyes:, then posts a one-line summary into another channel.
#
# 1. Fill in the two channel IDs below (see README → "Finding a channel id").
# 2. Try it safely, then for real:
#      mix slack_go_go_go.run react-and-forward --dry-run
#      mix slack_go_go_go.run react-and-forward
# 3. Set `enabled: true` to let the scheduler run it on its cron.
#
# Shipped `enabled: false` with placeholder ids, so validate/list/run all work but
# nothing fires on cron until you edit it.
import SlackGoGoGo.DSL

src = "C0123456789"   # TODO: replace with the source channel id
dst = "C9876543210"   # TODO: replace with the destination channel id

workflow "react-and-forward", schedule: "*/15 * * * *", enabled: false do
  # My last 20 messages in src.
  step(:fetch_my_recent, :slack_fetch_messages, channel: src, user: :me, limit: 20)

  # Keep only the ones that already carry :eyes:.
  filter(:only_eyed, has_reaction("eyes"))

  # Add :white_check_mark: to each of them.
  step(:tag_them, :slack_add_reaction, channel: src, reaction: "white_check_mark")

  # Post a one-line summary into dst.
  step(:summarize, :slack_post_message,
    channel: dst,
    text: "Tagged {{ count }} messages with :white_check_mark:"
  )
end
