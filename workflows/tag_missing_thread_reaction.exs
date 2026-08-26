# tag-missing-done: mark threads whose root matches a pattern and lack a reaction.
#
# Scenario 2. Fetches a channel, keeps only replies whose *thread root* matches
# /migration/i AND which do not yet have :done:, then adds :done: to them.
#
# 1. Fill in the channel ID below (see README → "Finding a channel id").
# 2. Try it safely, then for real:
#      mix slack_go_go_go.run tag-missing-done --dry-run
#      mix slack_go_go_go.run tag-missing-done
# 3. Set `enabled: true` to let the scheduler run it on its cron.
#
# Shipped `enabled: false` with a placeholder id, so validate/list/run all work but
# nothing fires on cron until you edit it.
import SlackGoGoGo.DSL

workflow "tag-missing-done", schedule: "0 * * * *", enabled: false do
  # Fetch up to 200 messages, resolving thread roots so the filter can read root text.
  step(:fetch_all, :slack_fetch_messages,
    channel: "C0123456789",
    limit: 200,
    resolve_thread_roots: true
  )

  filter(
    :needs_done,
    all_of([
      thread_root_matches(~r/migration/i),
      missing_reaction("done")
    ])
  )

  step(:mark_done, :slack_add_reaction, channel: "C0123456789", reaction: "done")
end
