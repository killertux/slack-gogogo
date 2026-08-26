# M5 — DSL + config loader (`.exs` → `%Workflow{}`)

**Milestone objective:** turn `.exs` workflow scripts into validated `%Workflow{}`
structs. A `SlackGoGoGo.DSL` (`workflow/2` macro, `step/3`, `filter/2`, re-exported
rule builders) and a `SlackGoGoGo.Config` loader that globs `workflows/*.exs`,
`Code.eval_file`s them, validates/normalises via the existing `Workflow.validate/1`,
and reports file-aware errors.

**Parent milestone:** `PLAN.md` → M5.

**Scope boundaries:** the runtime `{{ ... }}` template pass is **already** M4
(`Template`, applied by the runner per-step) — M5 does not re-implement it. Step
option schemas are **already** M3 (used by `Workflow.validate/1`) — M5 just invokes
them. Rules need **no** `nimble_options` schema: they are built by typed functions
(`has_reaction/1`, `all_of/1`, …), not parsed from data, and the `:filter` step's own
schema already enforces `where: %Rule{}`. No CLI task here (that's M7); the real
`workflows/` example files are M8 — M5 uses test fixtures.

---

## 1. Prerequisites (verified against the code)

- `SlackGoGoGo.Workflow.Workflow` — `new/1`, `step/3`, `validate/1` → `{:ok, normalized}`,
  `validate!/1`; struct fields `name, schedule, steps, vars, enabled`.
- `SlackGoGoGo.Workflow.StepSpec` — `name` (atom), `type` (atom), `options` (map).
- `SlackGoGoGo.Rules` facade — 9 predicate builders + `all_of/any_of/none_of` + `eval/3`.
- `config :slack_go_go_go, workflows_dir: Path.expand("../workflows", __DIR__)`.
- `Step.types/0` and `Step.resolve!/1`.

---

## 2. Deliverables (files that exist when M5 is done)

```
lib/slack_go_go_go/
├── dsl.ex                      # SlackGoGoGo.DSL
└── config.ex                   # SlackGoGoGo.Config + SlackGoGoGo.Config.Error
test/slack_go_go_go/
├── dsl_test.exs
├── config_test.exs
└── support/fixtures/workflows/
    ├── react_and_forward.exs              # valid (scenario 1)
    ├── tag_missing_thread_reaction.exs    # valid (scenario 2)
    ├── invalid_unknown_type.exs           # unknown step type
    ├── invalid_options.exs                # missing required option
    ├── not_a_workflow.exs                 # evaluates to something else
    └── raises.exs                         # raises at eval time
```

No `application.ex` change (loader + DSL are plain modules).

---

## 3. DSL — `SlackGoGoGo.DSL`

A `.exs` file ends with a `workflow ... do ... end` block that evaluates to a
`%Workflow{}`. `step/3` and `filter/2` are **plain functions** (their arguments are
already evaluated — e.g. `has_reaction("eyes")` is a `%Rule{}`, `channel: src` is a
resolved binding), so only `workflow/2` is a macro.

```elixir
defmodule SlackGoGoGo.DSL do
  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Workflow.Workflow

  # -- rule builders (re-exported so `import SlackGoGoGo.DSL` is enough) --
  defdelegate has_reaction(name),     to: Rules
  defdelegate missing_reaction(name), to: Rules
  defdelegate text_matches(re),       to: Rules
  defdelegate thread_root_matches(re),to: Rules
  defdelegate author_is(user),        to: Rules
  defdelegate is_thread_root(bool),   to: Rules
  defdelegate newer_than(duration),   to: Rules
  defdelegate older_than(duration),   to: Rules
  defdelegate in_channel(channel),    to: Rules
  defdelegate all_of(rules),          to: Rules
  defdelegate any_of(rules),          to: Rules
  defdelegate none_of(rules),         to: Rules

  @frame_key {__MODULE__, :frame}

  defmacro workflow(name, opts \\ [], do: block) do
    quote do
      SlackGoGoGo.DSL.begin_workflow(unquote(name), unquote(opts))

      try do
        unquote(block)
        SlackGoGoGo.DSL.end_workflow()
      after
        SlackGoGoGo.DSL.cleanup()
      end
    end
  end

  @doc "Registers a step into the current workflow block."
  def step(name, type, opts \\ []) do
    {n, o, steps} = Process.get(@frame_key, {nil, [], []})
    Process.put(@frame_key, {n, o, [Workflow.step(name, type, opts) | steps]})
    :ok
  end

  @doc "Shorthand for `step(name, :filter, where: rule)`."
  def filter(name, rule), do: step(name, :filter, where: rule)

  @doc false
  def begin_workflow(name, opts), do: (Process.put(@frame_key, {name, opts, []}); :ok)

  @doc false
  def end_workflow do
    {name, opts, steps} = Process.get(@frame_key, {nil, [], []})
    Process.delete(@frame_key)

    opts =
      opts
      |> Keyword.put(:name, name)
      |> Keyword.update(:vars, %{}, &normalize_vars/1)
      |> Keyword.put(:steps, Enum.reverse(steps))

    Workflow.new(opts)
  end

  @doc false
  def cleanup, do: (Process.delete(@frame_key); :ok)

  defp normalize_vars(vars) when is_map(vars), do: vars
  defp normalize_vars(vars) when is_list(vars), do: Map.new(vars)
end
```

Notes:

- The process-dictionary frame is **single-frame** (one workflow per `.exs` file).
  `begin_workflow` resets it; `end_workflow` pops-and-builds; the macro's `after`
  calls `cleanup/0` so a raising block can't leak the frame into the loader's process.
- `vars:` is accepted as a map or keyword list and normalised to a map (the
  `%Workflow{}` field type). `enabled:` and `schedule:` pass straight through to
  `Workflow.new/1`.
- `step/3` and `filter/2` are public and documented (they are the DSL surface the
  user writes); `begin_workflow`/`end_workflow`/`cleanup` are `@doc false`.

---

## 4. Loader — `SlackGoGoGo.Config`

```elixir
defmodule SlackGoGoGo.Config.Error do
  defstruct file: nil, line: nil, reason: nil
  @type t :: %__MODULE__{file: String.t() | nil, line: pos_integer() | nil, reason: term()}
end

defmodule SlackGoGoGo.Config do
  alias SlackGoGoGo.Config.Error
  alias SlackGoGoGo.Workflow.Workflow

  @spec load(keyword()) :: {:ok, %{String.t() => Workflow.t()}} | {:error, [Error.t()]}
  def load(opts \\ []) do
    dir = Keyword.get(opts, :workflows_dir) || Application.get_env(:slack_go_go_go, :workflows_dir)

    dir
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&load_file/1)
    |> collect()
  end

  @spec load!(keyword()) :: %{String.t() => Workflow.t()}
  def load!(opts \\ []), do: # load(opts) |> case {:ok,map}->map; {:error,es}->raise ArgumentError, format_errors(es)
end
```

### 4.1 `load_file/1`

```elixir
defp load_file(path) do
  {value, _binding} = Code.eval_file(path)

  case value do
    %Workflow{} = wf ->
      case Workflow.validate(wf) do
        {:ok, normalized} -> {:ok, normalized}
        {:error, reasons} -> {:error, %Error{file: path, reason: {:validation, reasons}}}
      end

    other ->
      {:error, %Error{file: path, reason: {:expected_workflow, other}}}
  end
rescue
  e ->
    {file, line} = eval_location(__STACKTRACE__, path)
    {:error, %Error{file: file, line: line, reason: {:eval, Exception.message(e)}}}
end
```

`eval_location/2` picks the first stacktrace frame whose `:file` is an `.exs` (else
the first frame), returning `{file, line}` — so eval errors carry file **and** line.

### 4.2 `collect/1`

- Split into `{:ok, workflow}` and `{:error, %Error{}}`.
- Detect **duplicate workflow names** across files → one `%Error{}` per duplicate.
- Return `{:ok, %{name => workflow}}` when no errors, else `{:error, errors}`
  (accumulated, so the CLI can list every problem at once).

### 4.3 Error formatting

`format_errors/1` renders one line per error — `file:line: reason` — so a single bad
file produces a precise, actionable message; `load!/1` raises `ArgumentError` with it.

---

## 5. Example `.exs` (fixtures now; `workflows/` copies in M8)

```elixir
# test/.../fixtures/workflows/react_and_forward.exs
import SlackGoGoGo.DSL

src = "C0123456789"   # channel id (name→id resolution is a later milestone)
dst = "C9876543210"

workflow "react-and-forward", schedule: "*/15 * * * *" do
  step :fetch_my_recent, :slack_fetch_messages,
    channel: src, user: :me, limit: 20

  filter :only_eyed, has_reaction("eyes")

  step :tag_them, :slack_add_reaction, channel: src, reaction: "white_check_mark"

  step :summarize, :slack_post_message,
    channel: dst, text: "Tagged {{ count }} messages with :white_check_mark:"
end
```

```elixir
# test/.../fixtures/workflows/tag_missing_thread_reaction.exs
import SlackGoGoGo.DSL

workflow "tag-missing-done", schedule: "0 * * * *" do
  step :fetch_all, :slack_fetch_messages,
    channel: "C0123456789", limit: 200, resolve_thread_roots: true

  filter :needs_done,
    all_of([thread_root_matches(~r/migration/i), missing_reaction("done")])

  step :mark_done, :slack_add_reaction, channel: "C0123456789", reaction: "done"
end
```

---

## 6. Tasks (ordered)

1. `SlackGoGoGo.DSL` — `workflow/2` macro, `step/3`, `filter/2`, rule re-exports,
   frame lifecycle (`begin/end/cleanup`).
2. `dsl_test.exs` — `import SlackGoGoGo.DSL` in the test module; assert a
   `workflow ... do ... end` block evaluates to the expected `%Workflow{}` (name,
   schedule, step order, `filter` → `:filter` with `where: %Rule{}`, `vars`
   normalisation). Also assert a raising block leaves no stale frame.
3. `SlackGoGoGo.Config.Error` + `SlackGoGoGo.Config` (`load/1`, `load!/1`,
   `load_file/1`, `collect/1`, `format_errors/1`).
4. Fixture `.exs` files (valid + the four invalid cases).
5. `config_test.exs`:
   - load the fixtures dir → `{:ok, map}` with both workflows **normalised**
     (defaults filled, e.g. `on_error: :halt` present in each step's options).
   - `invalid_unknown_type.exs` → error listing `unknown step type`.
   - `invalid_options.exs` → error listing the missing-option message.
   - `not_a_workflow.exs` → `expected_workflow` error.
   - `raises.exs` → eval error carrying file **and** line.
   - duplicate names (two valid files with the same `workflow` name) → duplicate error.

---

## 7. Verification / acceptance criteria

- [ ] `mix test` green, incl. the DSL→struct fidelity and the four invalid cases.
- [ ] `Config.load/1` returns `{:ok, %{name => %Workflow{}}}` for the two valid
      fixtures, with options normalised through `Workflow.validate/1`.
- [ ] A bad workflow file yields a precise, file(+line)-aware `%Config.Error{}` —
      "load fails before the app runs".
- [ ] The DSL surface is exactly what the `.exs` examples use: `workflow/2`,
      `step/3`, `filter/2`, the 9 predicates, and `all_of/any_of/none_of`.
- [ ] `load!/1` raises `ArgumentError` listing **all** errors at once.
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 8. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| Process-dictionary frame leak if a block raises | Macro wraps in `try/after` and calls `cleanup/0`; tested explicitly. |
| `workflow` name/opts → `%Workflow{}` field types | `vars` normalised to a map; `name`/`steps` filled in `end_workflow`; `Workflow.validate` catches the rest. |
| Channel **names** (`#foo`) still need an id lookup the `Api` lacks | M5 examples use channel **ids**; name→id resolution stays deferred (flagged in M3/M5, lands with a `conversations.list` lookup in M7+). |
| Rules "schemas" | None needed — rules are typed builders; the `:filter` step's `where: %Rule{}` schema already enforces the shape. |
| `Code.eval_file` runs in the caller process | Single-frame process dictionary is safe; `cleanup` guarantees no cross-load leakage. |
| Duplicate workflow names | Detected in `collect/1`; `load/1` returns all errors, `load!/1` raises. |
| `SlackGoGoGo.Config` vs `import Config` | Fully-qualified module; no collision with `config/*.exs`'s `Config`. |

## 9. Exit

M5 is **done** when every box in §7 is ticked. M6 (scheduler + state store) then
consumes `Config.load!/1` at boot to register cron jobs, and M7's
`mix slack_go_go_go.validate`/`list` reuse `load/1`.
