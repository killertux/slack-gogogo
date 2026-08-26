# M3 — Step framework + built-in steps

**Milestone objective:** the extensible step system — a `Step` behaviour with a
registry, a `Context` struct that flows between steps, and the ten built-in step
types (sources, a filter, a transform, and Slack/generic actions). Actions honour
`dry_run`, and every step declares a `nimble_options` `schema/0`.

**Parent milestone:** `PLAN.md` → M3.

**Scope boundaries:** steps are **stateless functions** — no supervised children, no
runner, no scheduler. `on_error` is declared here but enforced by the M4 runner. The
DSL (M5) will map `.exs` `step/3` calls onto these modules; M3 just provides the
modules and the registry.

---

## 1. Prerequisites (verified against the code)

- M1: `SlackGoGoGo.Slack.Api` — `history/2`, `replies/3`, `add_reaction/3`,
  `remove_reaction/3`, `post_message/3`, `users_info/1`; `Slack.client/0` reads
  `:client` from config (so a fake client is injectable).
- M1: `SlackGoGoGo.Slack.Auth.resolve_user/1` (`:me` → stored id, nil if unconfigured).
- M2: `SlackGoGoGo.Rules.eval/3`, builders, combinators, `default_env/0`; env keys
  `me`, `now`, `thread_roots`, `channels`.
- `SlackGoGoGo.Message` fields `ts, user, text, thread_ts, channel, reactions, raw`.

---

## 2. Deliverables (files that exist when M3 is done)

```
lib/slack_go_go_go/
├── workflow/
│   ├── step.ex                    # behaviour + registry + resolve!/types + build_env/1
│   └── context.ex                 # %Context{} struct + helpers
└── steps/
    ├── filter.ex                  # :filter
    ├── transform.ex               # :transform
    ├── log.ex                     # :log
    ├── http_request.ex            # :http_request
    └── slack/
        ├── fetch_messages.ex      # :slack_fetch_messages
        ├── fetch_thread_replies.ex# :slack_fetch_thread_replies
        ├── add_reaction.ex        # :slack_add_reaction
        ├── remove_reaction.ex     # :slack_remove_reaction
        ├── post_message.ex        # :slack_post_message
        └── reply_in_thread.ex     # :slack_reply_in_thread
test/slack_go_go_go/
├── support/fake_client.ex         # Client behaviour fake (records calls, canned replies)
├── workflow/step_test.exs
├── workflow/context_test.exs
└── steps/
    ├── filter_test.exs
    ├── transform_test.exs
    ├── slack/{fetch_messages,fetch_thread_replies,add_reaction,
    │          remove_reaction,post_message,reply_in_thread}_test.exs
    ├── http_request_test.exs
    └── log_test.exs
```

No `application.ex` change.

---

## 3. Context — `SlackGoGoGo.Workflow.Context`

```elixir
defmodule SlackGoGoGo.Workflow.Context do
  defstruct workflow: nil,   # %Workflow{} (M4); nil in M3
            messages: [],    # [%SlackGoGoGo.Message{}]
            vars: %{},       # template/var overrides (M4 resolves {{ ... }})
            results: %{},    # named step outputs (e.g. :count)
            state: %{},      # cross-step scratch (thread_roots, cursors in M6)
            run_id: nil,
            dry_run: false

  def new(opts \\ []) do
    struct!(__MODULE__, opts)
  end

  def put_messages(ctx, messages), do: %{ctx | messages: messages}
  def put_result(ctx, name, value), do: %{ctx | results: Map.put(ctx.results, name, value)}
  def put_results(ctx, map), do: %{ctx | results: Map.merge(ctx.results, map)}
  def put_state(ctx, key, value), do: %{ctx | state: Map.put(ctx.state, key, value)}
end
```

Convention: `results[:count]` always reflects the current message-set size (sources
and the filter update it), so the M4 template `{{ count }}` works out of the box.

---

## 4. Step behaviour + registry — `SlackGoGoGo.Workflow.Step`

```elixir
defmodule SlackGoGoGo.Workflow.Step do
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Slack.Auth

  @callback run(context :: Context.t(), options :: map()) ::
              {:ok, Context.t()} | {:error, term()}

  @callback schema() :: keyword()   # nimble_options schema for options

  # Shared, runner-read option (M4 enforces continue/halt; steps ignore it).
  @common [on_error: [type: {:in, [:continue, :halt]}, default: :halt]]

  @steps %{
    slack_fetch_messages: SlackGoGoGo.Steps.Slack.FetchMessages,
    slack_fetch_thread_replies: SlackGoGoGo.Steps.Slack.FetchThreadReplies,
    filter: SlackGoGoGo.Steps.Filter,
    transform: SlackGoGoGo.Steps.Transform,
    slack_add_reaction: SlackGoGoGo.Steps.Slack.AddReaction,
    slack_remove_reaction: SlackGoGoGo.Steps.Slack.RemoveReaction,
    slack_post_message: SlackGoGoGo.Steps.Slack.PostMessage,
    slack_reply_in_thread: SlackGoGoGo.Steps.Slack.ReplyInThread,
    http_request: SlackGoGoGo.Steps.HttpRequest,
    log: SlackGoGoGo.Steps.Log
  }

  def types, do: Map.keys(@steps)

  def resolve!(type) do
    Map.fetch!(@steps, type)
  end

  def common_options, do: @common

  @doc "Builds the `env` map for rule evaluation, resolving each key with overrides."
  def build_env(ctx) do
    %{
      me: Map.get(ctx.vars, :me) || safe_me(),
      now: Map.get(ctx.vars, :now) || DateTime.utc_now(),
      thread_roots: Map.get(ctx.state, :thread_roots) || %{},
      channels: Map.get(ctx.vars, :channels) || %{}
    }
  end

  defp safe_me do
    Auth.resolve_user(:me)
  rescue
    _ -> nil
  end
end
```

- Each step's `schema/0` returns `@common ++ <step-specific schema>`.
- `resolve!/1` raises on an unknown type — the M5 config loader catches it to fail
  fast at load, not at run time.
- Tests inject `vars.me` / `vars.now` / `vars.channels` / `state.thread_roots` to
  avoid the Auth GenServer; `safe_me/0` returns `nil` when Auth is unconfigured.

---

## 5. Built-in steps

### 5.1 Sources (fail hard — an unfetchable source halts the workflow)

**`SlackGoGoGo.Steps.Slack.FetchMessages`** (`:slack_fetch_messages`)

Options: `channel` (required id), `user` (`:me` | id, optional), `limit`, `max_pages`,
`resolve_thread_roots` (bool, default `false`).

```
run(ctx, opts):
  {:ok, messages, _meta} = Api.history(channel, limit:, max_pages:)   # else {:error, _}
  messages = filter by user (resolve :me via Auth.resolve_user) if opts[:user]
  ctx = ctx |> put_messages(messages) |> put_result(:count, length(messages))
  if opts[:resolve_thread_roots], ctx = resolve_thread_roots(ctx, messages)
  {:ok, ctx}
```

`resolve_thread_roots/2`: collect distinct `thread_ts` of replies
(`thread_ts != nil and thread_ts != ts`), fetch each root via
`Api.replies(channel, ts, max_pages: 1)` (the root is the first message), and merge
`%{root_ts => root}` into `ctx.state[:thread_roots]`. A failed root fetch is logged
and skipped (best-effort).

**`SlackGoGoGo.Steps.Slack.FetchThreadReplies`** (`:slack_fetch_thread_replies`)

Options: `channel` (required), `thread_ts` (required), `max_pages`.

```
run(ctx, opts): Api.replies(channel, thread_ts, max_pages:) → put_messages + count
```

### 5.2 Filter (pure) — `SlackGoGoGo.Steps.Filter` (`:filter`)

Options: `where` (required `%SlackGoGoGo.Rules.Rule{}`).

```
run(ctx, opts):
  env = Step.build_env(ctx)
  kept = Enum.filter(ctx.messages, &Rules.eval(opts.where, &1, env))
  {:ok, ctx |> put_messages(kept) |> put_result(:count, length(kept))}
```

### 5.3 Transform (pure) — `SlackGoGoGo.Steps.Transform` (`:transform`)

Options: `values` (keyword list of `name → expr`). `expr` is one of:
`:messages_count` (→ `length(messages)`), `:messages` (→ the list), or a literal.

```
run(ctx, opts):
  Enum.reduce(opts.values, ctx, fn {name, expr}, acc ->
    put_result(acc, name, eval_expr(expr, ctx))
  end)
```

### 5.4 Actions (best-effort + dry-run aware)

Actions **always return `{:ok, ctx}`**, recording per-item outcomes in `results`
(`<verb>_count`, `errors`). In `dry_run`, they log what they *would* do and skip the
Slack write. A shared private helper makes this uniform; the sketch for add-reaction:

```elixir
def run(ctx, opts) do
  channel = opts[:channel]   # optional; defaults to each message's own channel
  {ctx, ok, errors} =
    Enum.reduce(ctx.messages, {ctx, 0, []}, fn msg, {acc, ok, errs} ->
      target = channel || msg.channel
      case do_add(acc, opts.reaction, target, msg.ts) do
        :ok -> {acc, ok + 1, errs}
        {:error, e} -> {acc, ok, [{msg.ts, e} | errs]}
      end
    end)

  {:ok, ctx |> put_results(%{reactions_added: ok, errors: errors})}
end

defp do_add(%Context{dry_run: true}, reaction, channel, ts) do
  Logger.info("dry-run: would add :#{reaction}: to #{channel}/#{ts}")
  :ok
end
defp do_add(_ctx, reaction, channel, ts), do: Api.add_reaction(reaction, channel, ts)
```

| type | module | required opts | Slack call |
|------|--------|---------------|------------|
| `:slack_add_reaction` | `Steps.Slack.AddReaction` | `reaction` (`channel` optional → `msg.channel`) | `Api.add_reaction/3` |
| `:slack_remove_reaction` | `Steps.Slack.RemoveReaction` | `reaction` (`channel` optional) | `Api.remove_reaction/3` |
| `:slack_post_message` | `Steps.Slack.PostMessage` | `channel`, `text` | `Api.post_message/3` |
| `:slack_reply_in_thread` | `Steps.Slack.ReplyInThread` | `channel`, `thread_ts`, `text` | `Api.post_message(channel, text, thread_ts: ts)` |
| `:http_request` | `Steps.HttpRequest` | `method`, `url` (`headers`, `json`/`body` optional) | `Req.request/1` |
| `:log` | `Steps.Log` | `message` (`level` default `:info`) | `Logger.log/2` |

`post_message`/`reply_in_thread` record `results[:posted_ts]` /
`results[:posted_channel]`; `http_request` records `results[:http_status]` /
`results[:http_body]` / `results[:http_error]`. `log` always runs (not a Slack write).

---

## 6. Fake client (test seam)

`test/support/fake_client.ex` implements `@behaviour SlackGoGoGo.Slack.Client`:

- Backed by a named `Agent`: tests configure canned responses per method and read back
  the recorded `{method, params}` calls.
- `reset!/0`, `respond/2` (`method → response`), `calls/1` (`method → [params]`).
- Default response `{:ok, %{"ok" => true}}`.

Tests inject it via config (because `Api` reads `Slack.client/0` per request):

```elixir
setup do
  orig = Application.get_env(:slack_go_go_go, :slack)
  Application.put_env(:slack_go_go_go, :slack, Keyword.put(orig || [], :client, FakeClient))
  FakeClient.reset!()
  on_exit(fn -> Application.put_env(:slack_go_go_go, :slack, orig) end)
  :ok
end
```

Step tests then assert `FakeClient.calls(:reactions_add)` and `:conversations_history`
shapes, and — crucially — that `dry_run` produces **zero** Slack method calls.

---

## 7. Tasks (ordered)

1. `Workflow.Context` + helpers + tests.
2. `Workflow.Step` behaviour, `@steps` registry, `resolve!/1`, `types/0`,
   `common_options/0`, `build_env/1` + tests.
3. `test/support/fake_client.ex` + config-injection helper.
4. Source steps: `FetchMessages`, `FetchThreadReplies` (incl. `resolve_thread_roots`)
   + tests (fetch shape, user filter, `:me` resolution, root batching).
5. `Filter` step + tests (env injection, narrowing, `count`).
6. `Transform` step + tests (`:messages_count`, `:messages`, literals).
7. Action steps: `AddReaction`, `RemoveReaction`, `PostMessage`, `ReplyInThread` +
   tests (normal run and dry-run).
8. `HttpRequest` + `Log` steps + tests.
9. `schema/0` for every step (`nimble_options`), with `@common` merged in; a test that
   `NimbleOptions.validate!/2` accepts valid options and rejects invalid ones.

---

## 8. Verification / acceptance criteria

- [ ] `mix test` green; every step has a unit test against the `FakeClient`.
- [ ] `dry_run: true` provably emits **zero** Slack method calls across all action
      steps (asserted via `FakeClient.calls/1` == `[]`), while still recording intended
      actions in logs/`results`.
- [ ] `:filter` narrows a fixture message set correctly with `Rules.eval/3` and the
      injected `env` (including `thread_roots` populated by `resolve_thread_roots`).
- [ ] Sources set `results[:count]`; the filter updates it; `:transform` can set
      arbitrary results (e.g. `count`/`messages`).
- [ ] `resolve!/1` raises on an unknown type; `types/0` lists all ten.
- [ ] `schema/0` for each step validates required/optional options (invalid → error).
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 9. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| Channel **names** (`#foo`) need an id lookup the M1 `Api` doesn't expose | M3 steps take channel **ids**; name→id resolution is deferred to M5/M7 (a `conversations.list` lookup), keeping M3 self-contained. |
| `thread_root_matches` needs roots not in the fetched set | `resolve_thread_roots: true` on the fetch step batches `Api.replies/3` and stores `state.thread_roots`; the filter only reads it. |
| Actions shouldn't abort the whole run on one bad message | Actions are best-effort: always `{:ok, ctx}`, per-item errors in `results[:errors]`. Sources fail hard instead. |
| `dry_run` must be cheap and side-effect-free | Each action checks `ctx.dry_run` before its Slack/HTTP call and logs instead. |
| `on_error` belongs to the runner | Declared in `@common` + validated here; enforced by M4. |
| `:me` resolution depends on the Auth GenServer | `Step.build_env/1` guards it; tests inject `vars.me`/`vars.now` to stay hermetic. |
| Template `{{ count }}` must work without an explicit transform step | Sources and filter maintain `results[:count]` automatically. |

## 10. Exit

M3 is **done** when every box in §8 is ticked. M4 (workflow runner) then wires
`Step.resolve!/1` + `run/2` into a sequential `reduce_while` over a `%Workflow{}` and
implements fail-fast + `on_error` + the run report.
