# M8 — Example workflows + documentation

**Milestone objective:** make the bot usable day one — two real example workflows in
`workflows/`, a rewritten `README.md` covering token extraction, the DSL, rules,
steps, templates, the CLI, and safety, plus the reference tables and a `.gitignore`
guard for the state file.

**Parent milestone:** `PLAN.md` → M8.

**Scope boundaries:** no engine/CLI code changes (a generated-reference task is an
optional stretch, not required). This is documentation + the two `.exs` examples a
user copies and adapts.

---

## 1. Prerequisites (verified against the code)

- CLI: `mix slack_go_go_go.ping | list | validate [--dir] | run NAME [--dry-run] [--dir] | start`.
- Env secrets: `SLACK_SESSION_TOKEN`, `SLACK_SESSION_COOKIE`, `SLACK_BOT_TOKEN`
  (`config/runtime.exs`).
- Config: `workflows_dir` (defaults to `workflows/`), `:state` `dets_path: "state.dets"`.
- DSL surface: `workflow/2`, `step/3`, `filter/2` + 9 predicates + 3 combinators.
- `Step.types/0` and every step's exact option schema (§4 below, read from source).
- Templates: `{{ count }}`, `{{ results.foo }}`, `{{ vars.bar }}`.

---

## 2. Deliverables (files that exist when M8 is done)

```
workflows/
├── react_and_forward.exs             # scenario 1 (enabled: false, placeholder ids)
└── tag_missing_thread_reaction.exs   # scenario 2
README.md                             # full rewrite of the placeholder
.gitignore                            # + state.dets (and *.dets)
```

Optional stretch: `mix slack_go_go_go.reference` (dumps §3/§4 from `Step.types/0` +
`schema/0`), but the tables are **hand-maintained** for now.

---

## 3. The two example workflows

### 3.1 `workflows/react_and_forward.exs`

```elixir
# react-and-forward: re-react to my recent messages and forward a summary.
#
# 1. Fill in the two channel IDs below (see README → "Finding a channel id").
# 2. Try it safely, then for real:
#      mix slack_go_go_go.run react-and-forward --dry-run
#      mix slack_go_go_go.run react-and-forward
# 3. Set `enabled: true` to let the scheduler run it on its cron.
import SlackGoGoGo.DSL

src = "C0123456789"   # TODO: replace with the source channel id
dst = "C9876543210"   # TODO: replace with the destination channel id

workflow "react-and-forward", schedule: "*/15 * * * *", enabled: false do
  # My last 20 messages in src.
  step :fetch_my_recent, :slack_fetch_messages,
    channel: src, user: :me, limit: 20

  # Keep only the ones that already carry :eyes:.
  filter :only_eyed, has_reaction("eyes")

  # Add :white_check_mark: to each of them.
  step :tag_them, :slack_add_reaction, channel: src, reaction: "white_check_mark"

  # Post a one-line summary into dst.
  step :summarize, :slack_post_message,
    channel: dst,
    text: "Tagged {{ count }} messages with :white_check_mark:"
end
```

### 3.2 `workflows/tag_missing_thread_reaction.exs`

```elixir
# tag-missing-done: mark threads whose root matches a pattern and lack a reaction.
#
# Fetches the channel, keeps only replies whose *thread root* matches /migration/i
# AND which do not yet have :done:, then adds :done: to them.
import SlackGoGoGo.DSL

workflow "tag-missing-done", schedule: "0 * * * *", enabled: false do
  # Fetch up to 200 messages, resolving thread roots so the filter can read root text.
  step :fetch_all, :slack_fetch_messages,
    channel: "C0123456789", limit: 200, resolve_thread_roots: true

  filter :needs_done,
    all_of([
      thread_root_matches(~r/migration/i),
      missing_reaction("done")
    ])

  step :mark_done, :slack_add_reaction, channel: "C0123456789", reaction: "done"
end
```

Both ship with `enabled: false` and placeholder ids, so `validate`/`list`/`run` all
work against them but nothing fires on cron until the user edits them.

---

## 4. README outline (full rewrite of the `mix new` placeholder)

1. **What this is** — one paragraph: a configurable, scheduled Slack automation; it
   reuses the article's transport trick (the desktop session token) for *self-owned*
   automation, not impersonation.
2. **Quick start** — `mix deps.get` → export tokens → edit an example → `validate` →
   `run --dry-run` → `start`.
3. **Getting a token** (the article's principle):
   - session mode: `xoxc-` from `localStorage.localConfig_v2.teams.*.token` + the `d`
     cookie (`xoxd-`); export `SLACK_SESSION_TOKEN` / `SLACK_SESSION_COOKIE`.
   - bot mode (alternative): `SLACK_BOT_TOKEN` (`xoxb-`).
   - verify with `mix slack_go_go_go.ping`.
   - security note (full-power session; env-only, never commit).
4. **Finding a channel id** — open the channel in Slack, copy the `C…` id from the
   URL / "Copy link"; the DSL currently takes ids (name resolution is a future
   enhancement).
5. **Workflow files** — `.exs` under `workflows/`, one `workflow` per file,
   `import SlackGoGoGo.DSL`; `workflow "name", schedule:, enabled:, vars:` block with
   `step/3` / `filter/2`.
6. **Steps** — the table in §5.
7. **Rules** — the table in §6, plus `filter` usage.
8. **Templates** — `{{ count }}`, `{{ results.<name> }}`, `{{ vars.<name> }}`.
9. **Scheduling & cursors** — `schedule` (cron); `since: :last_run` delta workflows
   and the persisted high-water cursor (`state.dets`).
10. **CLI** — the five commands with example output.
11. **Safety & ethics** — self-owned, dry-run by default, token redaction, no
    impersonation (drawn from DESIGN §15).

---

## 5. Step reference table (for README §6)

Every step also accepts `on_error: :continue | :halt` (default `:halt`).

| type | kind | options |
|------|------|---------|
| `:slack_fetch_messages` | source | `channel`* (id), `user` (`:me`\|id), `limit`, `max_pages`, `resolve_thread_roots` (bool, default `false`), `since` (`:last_run`), `oldest`, `latest` |
| `:slack_fetch_thread_replies` | source | `channel`*, `thread_ts`*, `max_pages` |
| `:filter` | filter | `where`* (`%Rule{}`) |
| `:transform` | transform | `values`* (keyword list: `:messages_count` \| `:messages` \| literal) |
| `:slack_add_reaction` | action | `reaction`*, `channel` (defaults to each message's channel) |
| `:slack_remove_reaction` | action | `reaction`*, `channel` (defaults to each message's channel) |
| `:slack_post_message` | action | `channel`*, `text`* |
| `:slack_reply_in_thread` | action | `channel`*, `thread_ts`*, `text`* |
| `:http_request` | action | `method`* (`:get/:post/:put/:patch/:delete/:head/:options`), `url`*, `headers` (keyword), `json` (map), `body` (string) |
| `:log` | action | `message`*, `level` (default `:info`) |

`*` = required. Sources fail hard (`{:error}`); actions are best-effort; actions
honour `dry_run`.

---

## 6. Rule reference table (for README §7)

Predicates (builders → `%Rule{}`):

| builder | matches when |
|---------|--------------|
| `has_reaction("eyes")` | message carries that reaction (bare name, no `:` wrappers) |
| `missing_reaction("done")` | message does **not** carry it |
| `text_matches(~r/re/)` | `message.text` matches the regex |
| `thread_root_matches(~r/re/)` | the thread **root's** text matches (needs `resolve_thread_roots: true` for replies) |
| `author_is(:me \| "U123")` | author is the authenticated user / given id |
| `is_thread_root(true \| false)` | message is (not) a thread root |
| `newer_than("24h")` | message `ts` newer than now−duration (`s/m/h/d`) |
| `older_than("30m")` | message `ts` older than now−duration |
| `in_channel("C123" \| "#name")` | message channel equals the (resolved) id |

Combinators: `all_of([…])`, `any_of([…])`, `none_of([…])` (AND / OR / NOT-any).

---

## 7. `.gitignore`

Add:

```gitignore
# runtime cursor state
state.dets
*.dets
```

---

## 8. Tasks (ordered)

1. Write `workflows/react_and_forward.exs` (§3.1).
2. Write `workflows/tag_missing_thread_reaction.exs` (§3.2).
3. Rewrite `README.md` per §4 with the §5/§6 tables (and real `mix` command output).
4. Add `state.dets`/`*.dets` to `.gitignore`.
5. Smoke-verify end-to-end: `mix slack_go_go_go.validate` (both load),
   `mix slack_go_go_go.list` (both listed, `enabled: false`), and
   `mix slack_go_go_go.run react-and-forward --dry-run` (report printed, no writes) —
   against the fake client in a test or manually with a fixture `--dir`.

---

## 9. Verification / acceptance criteria

- [ ] `mix slack_go_go_go.validate` reports the two example workflows as valid.
- [ ] `mix slack_go_go_go.list` shows both with `enabled: false`.
- [ ] `mix slack_go_go_go.run react-and-forward --dry-run` prints a report and makes
      zero Slack writes.
- [ ] A new user can reproduce both article scenarios by copying the `.exs`, editing
      the channel ids, and following the README (token extraction → validate → run).
- [ ] README covers token extraction (session + bot), the DSL, steps, rules,
      templates, CLI, scheduling/cursors, and safety.
- [ ] `state.dets` / `*.dets` are git-ignored.
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 10. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| Examples can't run against real Slack with placeholder ids | Shipped `enabled: false` + `TODO` ids; README's "Finding a channel id" closes the gap. |
| Channel **names** (`#foo`) still unsupported | Documented; name→id resolution stays a future enhancement (needs a `conversations.list` lookup). |
| Reference tables drift from code | Hand-maintained now; an optional `mix …reference` introspection task is noted as a future guard. |
| Running examples before editing | They're `enabled: false`, so no cron fires; manual `run` uses whatever ids are present. |
| `state.dets` leak into git | Explicitly git-ignored. |

## 11. Exit

M8 is **done** when every box in §9 is ticked. M9 (hardening & observability) then
tunes rate limits, pagination, emoji validation, and log redaction for production.
