# A valid workflow — scenario 2: tag every migration thread reply that is missing
# a :done: reaction.
import SlackGoGoGo.DSL

workflow "tag-missing-done", schedule: "0 * * * *" do
  step(:fetch_all, :slack_fetch_messages,
    channel: "C0123456789",
    limit: 200,
    resolve_thread_roots: true
  )

  filter(
    :needs_done,
    all_of([thread_root_matches(~r/migration/i), missing_reaction("done")])
  )

  step(:mark_done, :slack_add_reaction, channel: "C0123456789", reaction: "done")
end
