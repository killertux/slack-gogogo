# M2 — Rule engine

**Milestone objective:** a pure, composable predicate engine over
`%SlackGoGoGo.Message{}` — a `%Rule{}` AST, an `eval/3`, three combinators
(`all_of`/`any_of`/`none_of`), nine leaf predicates, and the resolution `env`. Both
article scenarios become expressible as rule structs, backed by unit + `stream_data`
property tests.

**Parent milestone:** `PLAN.md` → M2.

**Scope boundaries:** this milestone is a **pure library** — no GenServer, no Slack
API calls, no DSL, no steps. `thread_root_matches` and `author_is(:me)` consume
already-resolved data from an `env` map; the *fetching* of that data is M3's job.
The DSL (`SlackGoGoGo.DSL`) that calls these builders lands in M5.

---

## 1. Prerequisites

- M1 complete: `SlackGoGoGo.Message` (fields `ts, user, text, thread_ts, channel,
  reactions, raw`; `reactions` is `[%{name, users, count}]`),
  `SlackGoGoGo.Slack.Auth.resolve_user/1`, `Auth.me/0`.
- Test conventions already in place: `SlackGoGoGo.Test.Fixtures.load!/1`,
  `Req.Test` stubs, `stream_data` in deps.

---

## 2. Deliverables (files that exist when M2 is done)

```
lib/slack_go_go_go/rules/
├── rule.ex                 # %Rule{} struct + eval/3 + low-level constructors
├── predicate.ex            # 9 leaf builders + evaluate/4 + duration/ts helpers
├── combinators.ex          # all_of/1, any_of/1, none_of/1
└── rules.ex                # public facade (SlackGoGoGo.Rules) re-exporting above
test/slack_go_go_go/rules/
├── predicate_test.exs
├── combinators_test.exs
├── rule_test.exs
└── rules_property_test.exs
```

No `application.ex` changes (nothing to supervise).

---

## 3. The `env` contract

`eval/3` takes an `env` map. Predicates never call out; they only read from it:

```elixir
env = %{
  me: "U0123456789",          # authenticated user id (author_is(:me))
  now: ~U[2026-03-09 10:00:00Z],  # DateTime, for newer_than/older_than
  thread_roots: %{},          # %{root_ts => %Message{}} for thread_root_matches
  channels: %{}               # %{"#name" => "Cid"} for in_channel name lookup
}
```

`SlackGoGoGo.Rules.default_env/0` returns
`%{me: nil, now: DateTime.utc_now(), thread_roots: %{}, channels: %{}}`.

---

## 4. Tasks

### 4.1 `%Rule{}` AST + `eval/3` — `SlackGoGoGo.Rules.Rule`

```elixir
defmodule SlackGoGoGo.Rules.Rule do
  @moduledoc false

  defstruct kind: :predicate,   # :predicate | :all | :any | :none
            predicate: nil,     # atom, when kind == :predicate
            args: nil,          # predicate argument, when kind == :predicate
            rules: []           # sub-rules, when kind in [:all, :any, :none]

  @type kind :: :predicate | :all | :any | :none
  @type t :: %__MODULE__{}

  # low-level constructors (used by Predicate / Combinators)
  def predicate(name, arg), do: %__MODULE__{kind: :predicate, predicate: name, args: arg}
  def all(rules), do: %__MODULE__{kind: :all, rules: rules}
  def any(rules), do: %__MODULE__{kind: :any, rules: rules}
  def none(rules), do: %__MODULE__{kind: :none, rules: rules}

  @spec eval(t(), SlackGoGoGo.Message.t(), map()) :: boolean()
  def eval(%__MODULE__{kind: :predicate} = r, msg, env),
    do: SlackGoGoGo.Rules.Predicate.evaluate(r.predicate, msg, r.args, env)

  def eval(%__MODULE__{kind: :all, rules: rules}, msg, env),
    do: Enum.all?(rules, &eval(&1, msg, env))

  def eval(%__MODULE__{kind: :any, rules: rules}, msg, env),
    do: Enum.any?(rules, &eval(&1, msg, env))

  def eval(%__MODULE__{kind: :none, rules: rules}, msg, env),
    do: not Enum.any?(rules, &eval(&1, msg, env))
end
```

Empty-list identities fall out naturally: `all([]) → true`, `any([]) → false`,
`none([]) → true`.

### 4.2 Combinators — `SlackGoGoGo.Rules.Combinators`

```elixir
defmodule SlackGoGoGo.Rules.Combinators do
  @moduledoc false
  def all_of(rules), do: SlackGoGoGo.Rules.Rule.all(rules)
  def any_of(rules), do: SlackGoGoGo.Rules.Rule.any(rules)
  def none_of(rules), do: SlackGoGoGo.Rules.Rule.none(rules)
end
```

(Named `all_of`/`any_of`/`none_of` because `and`/`or`/`not` are reserved.)

### 4.3 Leaf predicates — `SlackGoGoGo.Rules.Predicate`

Builders return a `%Rule{}`; a private `@evaluators` map dispatches evaluation, so
adding a predicate = one builder + one `*?/3` function + one map entry:

```elixir
defmodule SlackGoGoGo.Rules.Predicate do
  @moduledoc false
  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules.Rule

  # ---- builders (re-exported by the DSL in M5) ----
  def has_reaction(name),       do: Rule.predicate(:has_reaction, name)
  def missing_reaction(name),   do: Rule.predicate(:missing_reaction, name)
  def text_matches(re),         do: Rule.predicate(:text_matches, re)
  def thread_root_matches(re),  do: Rule.predicate(:thread_root_matches, re)
  def author_is(user),          do: Rule.predicate(:author_is, user)
  def is_thread_root(bool),     do: Rule.predicate(:is_thread_root, bool)
  def newer_than(duration),     do: Rule.predicate(:newer_than, duration)
  def older_than(duration),     do: Rule.predicate(:older_than, duration)
  def in_channel(channel),      do: Rule.predicate(:in_channel, channel)

  @evaluators %{
    has_reaction: &has_reaction?/3,
    missing_reaction: &missing_reaction?/3,
    text_matches: &text_matches?/3,
    thread_root_matches: &thread_root_matches?/3,
    author_is: &author_is?/3,
    is_thread_root: &is_thread_root?/3,
    newer_than: &newer_than?/3,
    older_than: &older_than?/3,
    in_channel: &in_channel?/3
  }

  @doc "Dispatches a predicate; raises on an unknown name (caught at config load)."
  def evaluate(name, msg, arg, env) do
    case Map.fetch(@evaluators, name) do
      {:ok, fun} -> fun.(msg, arg, env)
      :error -> raise ArgumentError, "unknown predicate: #{inspect(name)}"
    end
  end

  # ... private *?/3 implementations (below) ...
end
```

Semantics per predicate (documented, then implemented + unit-tested):

| predicate | matches when |
|-----------|--------------|
| `has_reaction(name)` | any `msg.reactions` entry has `.name == name` (bare name — no `:` wrappers; that's how Slack returns them) |
| `missing_reaction(name)` | no such reaction |
| `text_matches(~r//)` | `Regex.match?(re, msg.text || "")` |
| `thread_root_matches(~r//)` | the **thread root's** text matches (see §4.4) |
| `author_is(:me \| id)` | `msg.user ==` the resolved id (`:me` → `env.me`) |
| `is_thread_root(true\|false)` | root iff `msg.thread_ts == nil or msg.thread_ts == msg.ts` |
| `newer_than("24h")` | message ts > `env.now − duration` |
| `older_than("30m")` | message ts < `env.now − duration` |
| `in_channel("#n" \| id)` | `msg.channel ==` resolved id (`"#n"` → `env.channels["#n"]`) |

### 4.4 `thread_root_matches` resolution

```
root_ts = msg.thread_ts || msg.ts
root     = if root_ts == msg.ts, do: msg, else: env.thread_roots[root_ts]
matches  = root != nil and Regex.match?(re, root.text || "")
```

- A message that **is** its own root matches against itself (no lookup).
- A reply looks the root up in `env.thread_roots`; missing root → `false`.
- The **fetching** of `env.thread_roots` (via `Api.replies/3`) is deferred to the M3
  filter step; here it is just a map read.

### 4.5 Helpers (in `Predicate`, public for testing)

- `parse_duration/1` — `"90s" | "30m" | "2h" | "7d"` → integer seconds
  (`s`/`m`/`h`/`d` suffix; raises `ArgumentError` on bad input — config is trusted
  and M5 validates the format at load).
- `parse_ts/1` — Slack `ts` `"1700000000.000100"` → float epoch seconds
  (split on `.`, take the integer part). `nil` ts → `:error` (time predicates then
  return `false`).
- `ts_to_unix/1` used with `env.now` (`DateTime.to_unix/1`) for the time predicates.

### 4.6 Public facade — `SlackGoGoGo.Rules`

Thin module (`lib/slack_go_go_go/rules.ex`) that re-exports the whole surface via
`defdelegate` so M5 can `import SlackGoGoGo.Rules` and tests have one entrypoint:

```elixir
defmodule SlackGoGoGo.Rules do
  defdelegate eval(rule, message, env), to: SlackGoGoGo.Rules.Rule
  defdelegate has_reaction(name),        to: SlackGoGoGo.Rules.Predicate
  defdelegate missing_reaction(name),    to: SlackGoGoGo.Rules.Predicate
  defdelegate text_matches(re),          to: SlackGoGoGo.Rules.Predicate
  defdelegate thread_root_matches(re),   to: SlackGoGoGo.Rules.Predicate
  defdelegate author_is(user),           to: SlackGoGoGo.Rules.Predicate
  defdelegate is_thread_root(bool),      to: SlackGoGoGo.Rules.Predicate
  defdelegate newer_than(duration),      to: SlackGoGoGo.Rules.Predicate
  defdelegate older_than(duration),      to: SlackGoGoGo.Rules.Predicate
  defdelegate in_channel(channel),       to: SlackGoGoGo.Rules.Predicate
  defdelegate all_of(rules),             to: SlackGoGoGo.Rules.Combinators
  defdelegate any_of(rules),             to: SlackGoGoGo.Rules.Combinators
  defdelegate none_of(rules),            to: SlackGoGoGo.Rules.Combinators
  defdelegate parse_duration(duration),  to: SlackGoGoGo.Rules.Predicate
  defdelegate parse_ts(ts),              to: SlackGoGoGo.Rules.Predicate

  def default_env do
    %{me: nil, now: DateTime.utc_now(), thread_roots: %{}, channels: %{}}
  end
end
```

### 4.7 The two article scenarios, as `%Rule{}`

```elixir
# Scenario 1 — "the ones with reaction :eyes:"
rule1 = SlackGoGoGo.Rules.has_reaction("eyes")

# Scenario 2 — "thread root matches /migration/ AND missing :done:"
rule2 =
  SlackGoGoGo.Rules.all_of([
    SlackGoGoGo.Rules.thread_root_matches(~r/migration/i),
    SlackGoGoGo.Rules.missing_reaction("done")
  ])
```

Both are data; `SlackGoGoGo.Rules.eval(rule, message, env)` decides.

### 4.8 Tests

- **`predicate_test.exs`** — one focused test per predicate, building `%Message{}`
  inline (and reusing `Fixtures.load!("message.json")` where handy). Cover edge cases:
  `nil` text/ts/user, `:me` resolution, name→id channel resolution, thread-root vs
  reply, duration boundaries.
- **`combinators_test.exs`** — empty-list identities, single-rule passthrough,
  `none_of([r]) == not eval(r)`, nesting.
- **`rule_test.exs`** — `eval/3` dispatch, a nested `all_of(any_of(...))` case,
  and both article scenarios over fixture messages.
- **`rules_property_test.exs`** (`stream_data`):
  - generators: `gen_message/0` (random text/reactions/thread_ts/user/ts from small
    pools) and a depth-limited `gen_rule/0` (leaf predicates + `all/any/none` over
    lists of size 0–3).
  - properties:
    1. `eval/3` is total (always returns a boolean),
    2. `all_of([]) == true`, `any_of([]) == false`, `none_of([]) == true`,
    3. `none_of([r]) == not eval(r, m, env)`,
    4. De Morgan: `eval(any_of(rs), m, env) == not eval(all_of(Enum.map(rs, &none_of([&1])), m, env))`,
    5. commutativity of `all_of` / `any_of` under list reversal.

---

## 5. Verification / acceptance criteria

- [ ] `mix test` green — predicate, combinator, rule, and property suites pass.
- [ ] Both article scenarios evaluate correctly over fixture messages (scenario 2
      with a thread root that matches `~r/migration/i` and lacks `:done:` → `true`;
      with `:done:` present → `false`).
- [ ] `eval/3` is pure and total: no Slack call, no process, boolean for any input.
- [ ] `thread_root_matches` uses `env.thread_roots` and matches root-vs-reply correctly.
- [ ] `author_is(:me)` / `in_channel("#n")` resolve through `env` only.
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.
- [ ] Public surface (`SlackGoGoGo.Rules.*`) matches the names the M5 DSL examples use.

---

## 6. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| Predicate names must match the future DSL | Locked to DESIGN §6/§7: `has_reaction`, `missing_reaction`, `text_matches`, `thread_root_matches`, `author_is`, `is_thread_root`, `newer_than`, `older_than`, `in_channel`; `all_of`/`any_of`/`none_of`. |
| `thread_root_matches` needs an extra API fetch | Kept pure: it only reads `env.thread_roots`; the fetch is a M3 concern, so M2 stays a testable library. |
| Time predicates need injectable "now" | `env.now` (a `DateTime`), never `DateTime.utc_now()` inside the predicate. |
| Reaction names: colon-wrapped vs bare | Slack returns bare names (`"eyes"`); match exactly, no colon stripping. Document it. |
| `and`/`or`/`not` are reserved | Combinators are `all_of`/`any_of`/`none_of`; `none_of([r])` is the negation primitive. |
| Empty combinator lists | Defined identities (`all→true`, `any→false`, `none→true`) and pinned by tests. |

## 7. Exit

M2 is **done** when every box in §5 is ticked. M3 (step framework) then wraps
`SlackGoGoGo.Rules` in a `:filter` step that builds the `env` from `Auth` and
batched thread fetches.
