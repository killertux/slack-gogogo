# SlackGoGoGo — Design

A configurable, periodically-run Slack automation engine written in Elixir.

## 1. What problem this solves

The article's key insight is **transport, not AI**: Slack's desktop app stores a
full-power session token on the machine, and Slack's own Web API accepts it. That
means a plain process running on your laptop can read messages, add reactions, and
post — with no OAuth app, no admin approval, no review process.

This project reuses that *transport layer* for a legitimate, self-owned automation:
a declarative **rule engine + workflow engine** that runs on a schedule. You define
small steps (some touch Slack, some don't) and rules (filters over messages), and the
bot executes the whole pipeline periodically.

Examples this must support out of the box:

1. Fetch my last 20 messages from a channel → keep the ones with reaction `:eyes:` →
   add `:white_check_mark:` to them → post a summary message in another channel.
2. Fetch all messages in a channel → keep thread replies whose **thread root** matches a
   regex → keep only those **without** reaction `:done:` → (e.g.) add `:done:`.

The rule engine is the heart of the system and must stay trivial to extend.

---

## 2. Guiding principles

1. **Configuration is Elixir (`.exs`).** Workflows are written as small Elixir scripts
   using a lightweight DSL. Adding a rule or a step never requires editing the engine.
2. **Steps are a closed, registered set.** Each step is one module implementing a
   behaviour; a registry maps a `type` atom → module. Adding a step = one module +
   one registry entry.
3. **Rules are composable predicates.** Leaf predicates (`has_reaction`,
   `text_matches`, …) combined with `all_of` / `any_of` / `none_of`.
4. **Every step is a pipeline stage.** `sources` produce a message set, `filters`
   narrow it, `actions` act on it (and pass it through), `transforms` reshape it.
5. **Idempotency is a first-class concern.** Slack-side actions are naturally
   idempotent where possible (adding an existing reaction is a no-op), and the engine
   keeps per-workflow cursors for delta-style runs.
6. **Dry-run by default in development.** You can preview every Slack write before it
   happens.
7. **The token is a secret.** Loaded from the environment, never committed.

---

## 3. High-level architecture

```
                 ┌───────────────────────────────────────────────────────┐
                 │                     SlackGoGoGo OTP App                 │
                 │                                                       │
 .exs files  ──► │  Config          Scheduler (Quantum)                  │
 (workflows)     │  loader  ──►  ┌────────────────────────────┐          │
                 │   │           │  per-workflow cron entries │          │
                 │   ▼           └─────────────┬──────────────┘          │
                 │  Validated AST                │ trigger               │
                 │  (%Workflow{})                ▼                       │
                 │                     Workflow.Runner                   │
                 │                     (sequential steps)                │
                 │                          │  threads a Context         │
                 │              ┌───────────┼───────────────┐            │
                 │              ▼           ▼               ▼            │
                 │         Step registry: source / filter / action /     │
                 │                        transform modules              │
                 │                          │  │  │                      │
                 │              ┌───────────┘  │  └───────────┐          │
                 │              ▼              ▼              ▼          │
                 │        Rule Engine      Slack.Client   State store    │
                 │        (predicates)     (Req + auth)   (ETS + DETS)   │
                 └──────────────┼──────────────┼──────────────┼──────────┘
                                │              │              │
                          Regex/Jason   Slack Web API      cursor files
```

Two separate, independent layers:

- **Slack layer** — thin HTTP client that turns Slack Web API calls into normalised
  Elixir structs. Knows nothing about workflows.
- **Engine layer** — config, steps, rules, scheduler, state. Talks to Slack only
  through the `SlackGoGoGo.Slack.Client` behaviour, so it is fully unit-testable with a
  fake.

---

## 4. Module layout

Single OTP application (no umbrella — the domain is small and cohesive).

```
slack_go_go_go/
├── mix.exs
├── config/config.exs
├── config/runtime.exs              # token/cookie from ENV
├── workflows/                      # user-owned .exs configs (examples)
│   ├── react_and_forward.exs
│   └── tag_missing_thread_reaction.exs
├── lib/
│   ├── slack_go_go_go/
│   │   ├── application.ex          # supervision tree
│   │   ├── config.ex               # load + validate .exs → typed AST
│   │   ├── dsl.ex                  # workflow/step/rule builders (macros)
│   │   ├── cli.ex                  # Mix tasks / entrypoint
│   │   ├── message.ex              # normalised message struct
│   │   ├── workflow/
│   │   │   ├── workflow.ex         # %Workflow{} struct + validation
│   │   │   ├── runner.ex           # executes a workflow, returns report
│   │   │   ├── context.ex          # data passed between steps
│   │   │   ├── step.ex             # behaviour + registry
│   │   │   ├── scheduler.ex        # Quantum-backed periodic runner
│   │   │   └── state.ex            # idempotency cursors (ETS/DETS)
│   │   ├── rules/
│   │   │   ├── rule.ex             # rule AST + eval/1
│   │   │   ├── predicate.ex        # leaf predicates
│   │   │   └── combinators.ex      # all_of / any_of / none_of
│   │   ├── steps/
│   │   │   ├── filter.ex
│   │   │   ├── transform.ex
│   │   │   ├── log.ex
│   │   │   ├── http_request.ex
│   │   │   └── slack/
│   │   │       ├── fetch_messages.ex
│   │   │       ├── add_reaction.ex
│   │   │       ├── remove_reaction.ex
│   │   │       ├── post_message.ex
│   │   │       └── reply_in_thread.ex
│   │   └── slack/
│   │       ├── client.ex           # behaviour + Req implementation
│   │       ├── auth.ex             # session-token / bot-token modes
│   │       ├── api.ex              # one fn per Slack method
│   │       └── pagination.ex       # cursor + retry/backoff
│   └── ...
└── test/
    ├── support/fake_client.ex      # Req test adapter / mock
    ├── slack_go_go_go/rules/            # property + unit tests
    ├── slack_go_go_go/steps/
    └── slack_go_go_go/workflow/
```

---

## 5. Slack integration (the "same principle" part)

### 5.1 Auth modes

The `SlackGoGoGo.Slack.Auth` module supports two modes, selected by config:

| Mode | Credentials | Use case |
|------|-------------|----------|
| `session` (default) | user session token (`xoxc-*`) + session cookie (`d=xoxd-*`) | Exactly the article's approach: no app, no admin. |
| `bot` | OAuth token (`xoxb-*`) | Optional: a properly installed app, if/when preferred. |

**Session token extraction** (documented, not automated — user does it once):

1. Open Slack in the desktop app.
2. Open DevTools (`Ctrl/Cmd+Option+I`) → **Console**.
3. Read the session token from `localStorage` (`localConfig_v2` → the team's
   `token`) and the `d` cookie from **Application → Cookies** (`xoxd-*`).
4. Export them:
   ```bash
   export SLACK_SESSION_TOKEN="xoxc-..."
   export SLACK_SESSION_COOKIE="xoxd-..."
   ```

`auth.ex` validates the token with `auth.test` at boot and fails fast with a clear
message if it is expired/revoked.

> **Security note.** These tokens carry the full power of your desktop session. Store
> them only in the environment / a secrets manager, never in `config/` or git. Consider
> a dedicated Slack user (or a workspace bot) for anything shared or long-running.

### 5.2 HTTP client

- **Req** (over `Finch`/`Mint`) — modern, streaming, easy to plug a test adapter.
- **Jason** for JSON.
- Headers: `Authorization: Bearer <token>` (+ `Cookie: d=<cookie>` in session mode),
  `Content-Type: application/json; charset=utf-8`.
- **Rate limiting:** Slack returns `Retry-After` on 429 and has tier limits. The
  client wraps calls with:
  - automatic retry with exponential backoff + jitter on 429/5xx,
  - a simple token-bucket limiter (configurable QPS) to stay under tier limits,
  - `X-Slack-No-Retry: 1` on idempotent-safe calls where we prefer to fail fast.
- **Pagination:** `conversations.history` / `conversations.replies` return `has_more`
  + `response_metadata.next_cursor`. `pagination.ex` exposes `paginate/2` that drains
  cursors with a configurable `max_pages`.

### 5.3 Methods wrapped (thin `api.ex`)

| Method | Purpose |
|--------|---------|
| `auth.test` | validate + resolve the authenticated user id |
| `users.info` | resolve `:me` / names → user ids |
| `conversations.history` | fetch channel messages (limit, oldest/latest, cursor) |
| `conversations.replies` | fetch a thread's replies |
| `reactions.add` / `reactions.remove` | add / remove an emoji reaction |
| `chat.postMessage` | post a message |
| `chat.update` | edit a previously posted message |

Message payloads are normalised into `%SlackGoGoGo.Message{}` with `:ts`, `:user`,
`:text`, `:thread_ts`, `:channel`, `:reactions` (list of `%{name, users, count}`).

> Reactions are returned inline on messages by `conversations.history`, so
> `has_reaction` / `missing_reaction` filters are pure in-memory predicates — no extra
> API call per message.

---

## 6. Configuration model (`.exs` + DSL)

Workflows are Elixir scripts under `workflows/*.exs`. Each file `import`s
`SlackGoGoGo.DSL` and ends by evaluating to a `%Workflow{}` struct. The loader
`Code.eval_file`s the script and then validates the resulting struct.

Because `.exs` is real Elixir, the **static** parts of a workflow (channels, emoji,
limits, regexes) are ordinary values and bindings — no templating, no YAML. Only
**runtime** values produced by earlier steps (e.g. `{{ count }}`) use a tiny
template syntax, resolved against the `Context` just before a step runs.

```elixir
# workflows/react_and_forward.exs
import SlackGoGoGo.DSL

src = "#team-updates"
dst = "#archive"

workflow "react-and-forward", schedule: "*/15 * * * *" do
  step :fetch_my_recent, :slack_fetch_messages,
    channel: src,
    user: :me,          # resolves to the authenticated user id
    limit: 20

  filter :only_eyed, has_reaction("eyes")

  step :tag_them, :slack_add_reaction,
    channel: src,
    reaction: "white_check_mark"

  step :summarize, :slack_post_message,
    channel: dst,
    text: "Tagged {{ count }} messages with :white_check_mark:"
end
```

The second scenario:

```elixir
# workflows/tag_missing_thread_reaction.exs
import SlackGoGoGo.DSL

workflow "tag-missing-done", schedule: "0 * * * *" do
  step :fetch_all, :slack_fetch_messages,
    channel: "#incidents",
    limit: 200,
    resolve_thread_roots: true

  filter :needs_done,
    all_of([
      thread_root_matches(~r/migration/i),
      missing_reaction("done")
    ])

  step :mark_done, :slack_add_reaction,
    channel: "#incidents",
    reaction: "done"
end
```

### 6.1 The DSL surface

`SlackGoGoGo.DSL` exposes:

- `workflow/2` (macro) — opens a block; collects the `step`/`filter` calls inside and
  builds a `%Workflow{}`.
- `step/3` — `step(name, type, opts)`, where `type` is a registered atom
  (`:slack_fetch_messages`, `:filter`, `:slack_add_reaction`, …).
- `filter/2` — shorthand for `step(name, :filter, where: rule)`.
- Rule builders (see §7): `has_reaction/1`, `missing_reaction/1`, `text_matches/1`,
  `thread_root_matches/1`, `author_is/1`, `is_thread_root/1`, `newer_than/1`,
  `older_than/1`, `in_channel/1`, and combinators `all_of/1`, `any_of/1`, `none_of/1`.

Options are validated with `nimble_options` schemas at load time: unknown step type,
bad rule shape, or a missing channel produces a clear error at startup — not at run
time.

### 6.2 Trust model

A `.exs` file is arbitrary code, exactly like the rest of the application. Treat
workflow files as trusted input (same trust level as your source and `config/`); the
engine does **not** sandbox them.

---

## 7. Rule engine

Rules are **data** built by DSL functions, evaluated against a single `%Message{}`.
The DSL builders return `%SlackGoGoGo.Rules.Rule{}` structs:

```
combinator := all_of([rule, ...])    # AND
            | any_of([rule, ...])    # OR
            | none_of([rule, ...])   # NOT any

predicate  := has_reaction(emoji)
            | missing_reaction(emoji)
            | text_matches(~r/regex/)
            | thread_root_matches(~r/regex/)
            | author_is(:me | "U123ABC")
            | is_thread_root(true | false)
            | newer_than("24h") | older_than("30m")
            | in_channel("#general" | "C123")
```

> The combinators are named `all_of` / `any_of` / `none_of` rather than `and` / `or` /
> `not` because those are reserved operators in Elixir and cannot be cleanly imported.

Semantics:

- `has_reaction` / `missing_reaction` read the message's inline `reactions` list.
- `text_matches` runs `Regex.match?/2` against the message text (regexes are native
  `~r//` literals — no escaping layer).
- `thread_root_matches` compares against the **thread root's** text. Implementation:
  - if the fetched set already contains the root (`thread_ts == root ts`), use it;
  - otherwise the filter step may batch-fetch roots via `conversations.replies`
    (a step-level option `resolve_thread_roots: true`) and cache them.
- `author_is(:me)` resolves to the authenticated user id.

### Implementation

`rules/rule.ex` defines the `%Rule{}` AST nodes and `eval(message, rule, env) ::
boolean`. Leaf predicates live in `rules/predicate.ex` as a map `name → (fn msg,
opts, env → bool)`; combinators are structural recursion. Adding a predicate = one
clause in that map (plus a one-line DSL builder in `dsl.ex`).

The `filter` step applies the rule to the current message set and keeps matches:

```
filter(ctx, opts) =
  keep = Enum.filter(ctx.messages, &Rule.eval(&1, opts.where, ctx.vars))
  %{ctx | messages: keep}
```

### Why this stays "easy"

- A rule is a plain struct — no custom parser (Elixir is the parser).
- Combinators are the same three functions everywhere (`all_of`/`any_of`/`none_of`).
- The evaluator is ~30 lines; predicates are one-liners.
- Unit + property tests can exhaustively verify combinator semantics.

---

## 8. Step model

### 8.1 Behaviour

```elixir
defmodule SlackGoGoGo.Workflow.Step do
  @callback run(context :: SlackGoGoGo.Workflow.Context.t(),
                options :: map()) ::
              {:ok, SlackGoGoGo.Workflow.Context.t()} | {:error, term()}

  @callback schema() :: keyword()   # validation for options
end
```

### 8.2 Registry

`step.ex` keeps `@steps %{slack_fetch_messages: ...Step, filter: ...}` plus
`resolve!/1` that raises on an unknown type (caught by config validation).

### 8.3 Context (the data that flows between steps)

```elixir
defmodule SlackGoGoGo.Workflow.Context do
  defstruct workflow: nil,       # %Workflow{}
            messages: [],        # current message set (Enumerable of %Message{})
            vars: %{},           # merged runtime values for {{ ... }} templates
            results: %{},        # named outputs (counts, ids, bodies)
            state: %{},          # read/written to the state store
            run_id: nil,
            dry_run: false
end
```

### 8.4 Built-in steps

| type | kind | description |
|------|------|-------------|
| `:slack_fetch_messages` | source | fetch channel history (limit, user, window) |
| `:slack_fetch_thread_replies` | source | fetch replies for a root `ts` |
| `:filter` | filter | keep messages matching a rule |
| `:transform` | transform | reshape/select fields, compute `results` |
| `:slack_add_reaction` | action | add a reaction to each message |
| `:slack_remove_reaction` | action | remove a reaction |
| `:slack_post_message` | action | post a message (templated text) |
| `:slack_reply_in_thread` | action | reply in a thread |
| `:http_request` | action | generic HTTP call (webhooks, external APIs) |
| `:log` | action | write context to the logger |

Every action step accepts a `dry_run: true` behaviour (log what it *would* do, skip
the write). Sources and filters are pure and always run.

---

## 9. Workflow execution

```
Runner.run(workflow, opts) =
  ctx = Context.new(workflow, opts)
  Enum.reduce_while(workflow.steps, {:ok, ctx}, fn step, {:ok, ctx} ->
    case Step.resolve!(step.type).run(ctx, step.options) do
      {:ok, ctx2} -> {:cont, {:ok, ctx2}}
      {:error, e} -> {:halt, {:error, {step.name, e}}}
    end
  end)
  |> then(&report/1)
```

- **Sequential, fail-fast by default.** A step error halts the pipeline and is logged.
  Optional per-step `on_error: :continue | :halt` for resilience.
- **Report** is returned (and logged) with per-step timing, counts, and any errors.
- **Dry-run** flips `ctx.dry_run`, which action steps honour.

---

## 10. Scheduling

- **Quantum** for cron: pure Elixir, no external DB, integrates with the supervision
  tree. Each enabled workflow with a `schedule` registers a job.
- The scheduler calls `Runner.run/2` in a `Task.Supervisor` so a slow run can't block
  the ticker; a mutex (per workflow) prevents overlapping runs.
- Manual trigger: `mix slack_go_go_go.run <name>` (see CLI).

---

## 11. State & idempotency

Two mechanisms, both backed by `State` (ETS in-memory + optional DETS file for
survival across restarts):

1. **Cursors (delta mode).** Per workflow, store `last_run_at` and the high-water-mark
   `ts`. A `:slack_fetch_messages` step with `since: :last_run` fetches only new
   messages. This makes "process new stuff" workflows incremental.
2. **Natural idempotency.** Slack-side writes are designed to be re-runnable:
   `reactions.add` of an already-present reaction is a no-op; `chat.postMessage`
   supports a client-supplied `dedupe` key. The runner also records processed message
   `ts` set per workflow for actions that need it.

The default `react-and-forward` example (last 20 messages) is a sliding window, so it
relies on natural idempotency; delta examples use cursors.

---

## 12. CLI

```bash
mix slack_go_go_go.run                    # once
mix slack_go_go_go.run <name>             # run one workflow now
mix slack_go_go_go.run <name> --dry-run   # preview writes
mix slack_go_go_go.list                   # list loaded workflows + schedules
mix slack_go_go_go.validate               # load all .exs, print errors
mix slack_go_go_go.start                  # start the scheduler (also `mix run --no-halt`)
```

---

## 13. Dependencies

| Dep | Purpose |
|-----|---------|
| `req` | HTTP client |
| `jason` | JSON |
| `quantum` | cron scheduling |
| `nimble_options` | step/rule option validation |
| `credo` / `dialyxir` (dev) | linting / type checks |
| `stream_data` (test) | property tests for the rule engine |

No YAML parser is needed — `.exs` files load via the standard library's
`Code.eval_file/1`.

Deliberately **no** Ecto/Postgres: the persistence need is a cursor + a small set,
which ETS/DETS covers.

---

## 14. Testing strategy

- **Rule engine:** exhaustive unit + `stream_data` property tests (combinator laws,
  predicate combinations).
- **DSL:** tests asserting that `.exs` files compile to the expected `%Workflow{}`.
- **Steps:** unit tests against a `FakeClient` (the `Client` behaviour) with canned
  Slack payload fixtures (`.json`).
- **Workflow:** integration tests asserting the full pipeline over the fake client,
  including dry-run (assert zero write calls) and error halting.
- **Config loader:** table tests of valid/invalid `.exs` files.
- **Slack client:** `Req` plug test adapter (or `Bypass`) to verify request shape,
  headers, retry/backoff, and pagination without a network.

---

## 15. Safety & ethics (context from the article)

This project is a **self-owned automation**, not impersonation: it acts on the
operator's own account, on explicit rules, and never generates replies in someone
else's voice. Still, the same transport is powerful, so:

- Dry-run is the default in development; writes are opt-in.
- The token is treated as a secret (env-only, never logged).
- No `:slack_post_message` step may impersonate another user (Slack itself blocks
  this); all writes come from the authenticated session's identity.
- Logs redact tokens/cookies and message bodies by default.

---

## 16. Open decisions (defaults chosen, alternatives noted)

1. **Config format** — *default*: `.exs` Elixir scripts with the `SlackGoGoGo.DSL`
   (native regexes, real bindings, compile-time catch of typos). *Alternative*: YAML,
   if non-programmers must hand-edit configs — rejected here because `.exs` is more
   expressive and needs no parser.
2. **Persistence** — *default*: ETS + DETS. *Alternative*: SQLite (`exqlite`) if
   per-message tracking grows large.
3. **Scheduler** — *default*: Quantum. *Alternative*: Oban + Postgres if you later
   want durable, distributed jobs.
4. **Token mode** — *default*: session token (matches the article). *Alternative*:
   `xoxb` bot token for a more "official" deployment.
