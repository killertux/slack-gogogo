# SlackGoGoGo

A configurable, scheduled Slack automation written in Elixir. It reuses the Slack
desktop/web session token (the same trick the linked article describes) to drive
**self-owned** automation on your *own* account — reacting to your messages, tagging
threads, and posting summaries — on cron-like schedules.

This is **not** impersonation: it acts on the operator's own session, on explicit
rules, and never writes in someone else's voice. It is the control plane for the kind
of small, personal workflows you'd otherwise do by hand.

---

## Quick start

```bash
mix deps.get
```

1. Add your Slack credentials to a `.env` file — copy [`.env.example`](.env.example) and fill it in (see [Getting a token](#getting-a-token)).
2. Verify with `mix slack_go_go_go.ping`.
3. Copy and edit one of the two shipped examples under [`workflows/`](workflows/):
   - `react_and_forward.exs` — tick your recent messages and forward a summary.
   - `tag_missing_thread_reaction.exs` — tag migration threads missing a reaction.
4. Validate your edit:

   ```bash
   mix slack_go_go_go.validate
   mix slack_go_go_go.run react-and-forward --dry-run    # preview, no Slack writes
   ```

5. Schedule it:

   ```bash
   mix slack_go_go_go.list
   mix slack_go_go_go.start
   ```

Each `.exs` under `workflows/` is one workflow. You add your own by dropping a file
there; `validate`, `list`, and `run` all load the directory fresh.

---

## Getting a token

SlackGoGoGo supports either the **session** token (what the desktop/web client uses)
or a **bot** token.

The simplest way to provide them is a `.env` file: copy [`.env.example`](.env.example)
to `.env`, fill in the values, and the app loads it at boot (already-exported shell
variables take precedence).

### Session mode (`xoxc-` + the `d` cookie)

The web client stores its session token in `localStorage`:

```text
localStorage.localConfig_v2.teams.<team_id>.token   # starts with xoxc-
```

That token is only half the story — requests also carry a cookie literally named
`d` (a `xoxd-…` value). Export both:

```bash
export SLACK_SESSION_TOKEN="xoxc-..."
export SLACK_SESSION_COOKIE="xoxd-..."
```

### Bot mode (`xoxb-`)

As an alternative, a bot token from the Slack app settings:

```bash
export SLACK_BOT_TOKEN="xoxb-..."
```

### Verify

```bash
mix slack_go_go_go.ping
```

When unconfigured, that prints exactly where to get the values:

```text
mode: unconfigured
Slack credentials are missing or invalid.

Obtain them from a signed-in Slack desktop/browser session and export:

  SLACK_SESSION_TOKEN  (xoxc-... from localStorage.localConfig_v2.teams.*.token)
  SLACK_SESSION_COOKIE (xoxd-... the cookie literally named `d`)

or, for a bot, export SLACK_BOT_TOKEN (xoxb-...). If a `xoxc` session token is
rejected, try setting the base URL to https://api.slack.com/api/ via the
`:slack_go_go_go, :slack, :base_url` config.
```

**Security note:** the session token is a *full-power* credential for your account.
Keep it in `.env` (which is git-ignored) or the environment — **never** commit it, and
do not paste it into a workflow file. All CLI output is redacted so a leaked token in
a log line never reaches the terminal.

---

## Finding a channel id

The DSL takes channel **ids**, not names. To find one, open the channel in Slack and
copy the `C…` id from the URL or via **Copy link**:

```text
https://app.slack.com/client/T0123456/C0123456789   ← the id is C0123456789
```

Name→id resolution (`#general`) is a future enhancement.

---

## Workflow files

Workflow files are ordinary Elixir scripts under `workflows/`, each evaluating to a
single `workflow ... do ... end` block. Import the DSL and declare steps/filters in
order:

```elixir
import SlackGoGoGo.DSL

workflow "my-wf", schedule: "*/15 * * * *", enabled: true, vars: %{} do
  step(:fetch, :slack_fetch_messages, channel: "C0123456789", limit: 20)
  filter(:interesting, text_matches(~r/ticket/i))
  step(:log_it, :log, message: "kept {{ count }}")
end
```

- `workflow name, schedule:, enabled:, vars:` — `schedule` is a cron string (see
  [Scheduling & cursors](#scheduling--cursors)); `enabled: false` (the shipped
  default) stops a workflow firing on cron while still letting `validate`/`run` use it.
- `step(name, type, opts)` — one step, validated against the type's schema at load.
- `filter(name, rule)` — shorthand for `step(name, :filter, where: rule)`.

The two shipped examples, both `enabled: false` with placeholder ids, are a good
starting point once you've filled in your channel ids.

---

## Steps

Each step is a `type` plus validated options; the common option `on_error: :continue | :halt`
(default `:halt`) is present on every step. **Sources** fail hard (an unresolvable fetch
halts the workflow); **actions** are best-effort and honour `dry_run`.

| type | kind | options |
|------|------|---------|
| `:slack_fetch_messages` | source | `channel`* (id), `user` (`:me`\|id), `limit`, `max_pages`, `resolve_thread_roots` (bool, default `false`), `since` (`:last_run`), `within` (default `"12h"`), `oldest`, `latest` |
| `:slack_fetch_thread_replies` | source | `channel`*, `thread_ts`*, `max_pages` |
| `:filter` | filter | `where`* (`%Rule{}`) |
| `:transform` | transform | `values`* (keyword: `:messages_count` \| `:messages` \| literal) |
| `:slack_add_reaction` | action | `reaction`*, `channel` (defaults to each message's channel) |
| `:slack_remove_reaction` | action | `reaction`*, `channel` (defaults to each message's channel) |
| `:slack_post_message` | action | `channel`*, `text`* |
| `:slack_reply_in_thread` | action | `channel`*, `thread_ts`*, `text`* |
| `:slack_forward_messages` | action | `channel`* (destination), `prefix` (optional) — posts each message's text verbatim |
| `:http_request` | action | `method`* (`:get/:post/:put/:patch/:delete/:head/:options`), `url`*, `headers` (keyword), `json` (map), `body` (string) |
| `:log` | action | `message`*, `level` (default `:info`) |

`*` = required. A source sets `results[:count]`; a filter narrows it; actions record
their own results (e.g. `:slack_add_reaction` → `results[:reactions_added]`).

---

## Rules

`filter/2` keeps the messages matching a rule. Predicates build a `%Rule{}`; the
combinators combine several.

Predicates:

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

```elixir
filter(:needs_done, all_of([
  thread_root_matches(~r/migration/i),
  missing_reaction("done")
]))
```

---

## Templates

String options are resolved at run time. `{{ count }}` reads `results[:count]`;
`results.<name>` and `vars.<name>` read the respective maps:

| form | meaning |
|------|---------|
| `{{ count }}` | `results[:count]`, else `vars[:count]`, else `""` |
| `{{ results.foo }}` | `results[:foo]` |
| `{{ vars.bar }}` | `vars[:bar]` |

Variables come from the workflow's `vars:` keyword (set at declaration) and from
each step's `results`. The example post-message uses one:

```elixir
step(:summarize, :slack_post_message,
  channel: dst,
  text: "Tagged {{ count }} messages with :white_check_mark:"
)
```

---

## Scheduling & cursors

`schedule` is a standard 5-field cron string (e.g. `"*/15 * * * *"`, `"0 * * * *"`).
The scheduler only registers a job for a workflow that is **both** `enabled: true`
**and** has a binary `schedule`. `mix slack_go_go_go.start` boots the app and keeps
the scheduler (and Quantum) running.

For delta-style workflows, the fetch step accepts `since: :last_run` — it reads the
workflow's persisted high-water timestamp and only fetches messages newer than the
last processed one, advancing the cursor after a successful run. That cursor lives in
the DETS state file (`state.dets`, cwd-relative and git-ignored).

---

## CLI

```text
mix slack_go_go_go.ping                       # verify credentials / print auth mode
mix slack_go_go_go.list                       # loaded workflows + registered jobs
mix slack_go_go_go.validate [--dir PATH]      # pre-flight: load + validate all workflows
mix slack_go_go_go.run NAME [--dry-run] [--dir PATH]
mix slack_go_go_go.start                      # boot and run the scheduler
```

### `list`

```text
NAME               SCHEDULE      ENABLED
react-and-forward  */15 * * * *  false
tag-missing-done   0 * * * *     false
scheduled jobs:
```

The scheduled-jobs line shows which workflows have an actually-registered cron job
(empty here because the examples are `enabled: false`).

### `validate`

```text
OK: 2 workflow(s) loaded
NAME               SCHEDULE      ENABLED
react-and-forward  */15 * * * *  false
tag-missing-done   0 * * * *     false
scheduled jobs:
```

On an invalid file it lists every problem and exits non-zero:

```text
workflows/my_bad.exs: workflow validation failed:
  - step 1: unknown step type :totally_unknown
```

### `run`

Runs one workflow by name under its per-workflow lock. `--dry-run` resolves templates
but makes **zero** Slack writes:

```text
$ mix slack_go_go_go.run react-and-forward --dry-run
workflow: react-and-forward
status:   ok
run_id:   6F4B5C1A2D8E9F0B7C3A
duration: 3ms
steps:
  name             type                   status  duration_ms  error
  fetch_my_recent  :slack_fetch_messages  ok      2
  only_eyed        :filter                ok      0
  tag_them         :slack_add_reaction    ok      1
  summarize        :slack_post_message    ok      0
results: count=1, errors=[], posted_channel=C9876543210, reactions_added=1
```

(`run_id` and `duration` vary per run.)

### `start`

```text
scheduler started — 0 job(s):
```

Boots the app (Scheduler + Quantum) and blocks; stop it with `Ctrl-C`.

---

## Safety & ethics

This is **self-owned automation**, not impersonation: it acts on the operator's own
account, on explicit rules, and never generates replies in someone else's voice
(Slack itself blocks writes from the wrong identity). Still, the same transport is
powerful, so:

- **Dry-run** is the safe path — preview every workflow before it writes.
- The token is a **secret**: environment-only, never committed, and redacted in all
  CLI output.
- Writes come from the authenticated session's identity only.
- Shipped examples run with `enabled: false` and placeholder ids, so nothing fires
  until you edit them deliberately.

---

## Development

```bash
MIX_ENV=test mix test
MIX_ENV=test mix credo --strict
MIX_ENV=dev mix dialyzer
```
