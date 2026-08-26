# M4 — Workflow runner

**Milestone objective:** execute a `%Workflow{}` end-to-end — a `Workflow` struct with
validation, a `Runner` that reduces steps sequentially (fail-fast, `on_error`,
per-step timing), runtime `{{ ... }}` template resolution, and a per-workflow mutex.
`Runner.run/2` returns a structured report; both article scenarios run over the
`FakeClient`.

**Parent milestone:** `PLAN.md` → M4.

**Scope boundaries:** no DSL (M5), no scheduler/cron (M6), no state store (M6). The
runner only *executes* a workflow handed to it; `schedule` is stored but unused until
M6. `on_error` (declared in M3) is now **enforced** here.

---

## 1. Prerequisites (verified against the code)

- `SlackGoGoGo.Workflow.Step` — `run/2`, `schema/0`, `resolve!/1`, `types/0`,
  `common_options/0`, `build_env/1`.
- `SlackGoGoGo.Workflow.Context` — `new/1`, `put_messages/2`, `put_result/3`,
  `put_results/2`, `put_state/3`; fields `workflow, messages, vars, results, state,
  run_id, dry_run`.
- Ten step modules registered under atoms (`:slack_fetch_messages`, `:filter`,
  `:transform`, `:slack_add_reaction`, `:slack_post_message`, …).
- `SlackGoGoGo.Test.FakeClient` + `SlackGoGoGo.Test.ClientCase` (config-seam fake).
- Sources return `{:error, _}` on fetch failure; actions are best-effort `{:ok, ctx}`.

---

## 2. Deliverables (files that exist when M4 is done)

```
lib/slack_go_go_go/workflow/
├── workflow.ex        # %Workflow{} + %StepSpec{} + step/3 + validate/1 + validate!/1
├── template.ex        # {{ ... }} runtime template resolver
├── lock.ex            # :global.trans-backed per-workflow mutex
└── runner.ex          # Runner.run/2 + run_locked/2 + Report + StepReport
test/slack_go_go_go/workflow/
├── workflow_test.exs
├── template_test.exs
├── lock_test.exs
└── runner_test.exs    # incl. both article scenarios + error-halt + dry-run
```

No `application.ex` change — the lock uses OTP's `:global` (no supervised child).

---

## 3. `%Workflow{}` + `%StepSpec{}` — `SlackGoGoGo.Workflow.Workflow`

```elixir
defmodule SlackGoGoGo.Workflow.StepSpec do
  defstruct name: nil, type: nil, options: %{}
  @type t :: %__MODULE__{name: atom(), type: atom(), options: map()}
end

defmodule SlackGoGoGo.Workflow.Workflow do
  alias SlackGoGoGo.Workflow.StepSpec

  defstruct name: nil,     # String.t() — the DSL `workflow "name"` string
            schedule: nil, # cron string | nil (M6 reads it)
            steps: [],     # [StepSpec.t()]
            vars: %{},     # top-level vars merged into Context.vars
            enabled: true

  @type t :: %__MODULE__{
          name: String.t() | nil,
          schedule: String.t() | nil,
          steps: [StepSpec.t()],
          vars: map(),
          enabled: boolean()
        }

  @doc "Builds a step entry: `Workflow.step(:fetch, :slack_fetch_messages, channel: \"C1\")`."
  def step(name, type, options \\ %{}), do: %StepSpec{name: name, type: type, options: Map.new(options)}

  @doc "Builds a `%Workflow{}` from a keyword list."
  def new(attrs), do: struct!(__MODULE__, attrs)

  # validate/1 → {:ok, normalized} | {:error, [reason]}; validate!/1 → normalized | raise
end
```

### Validation (`validate/1`, `validate!/1`)

Checks, in order, returning `{:error, reasons}` (accumulated) or a **normalised**
workflow (option defaults applied via `NimbleOptions.validate!/2`):

1. `name` is a non-empty binary.
2. `steps` is a non-empty list of `%StepSpec{}`.
3. every `type` resolves (`Step.resolve!/1` — rescue `KeyError` → `unknown_type`).
4. every `name` is an atom and unique.
5. every `options` validates against `resolve!(type).schema()`; store the
   `NimbleOptions.validate!` output (with defaults like `on_error: :halt` filled in).

---

## 4. Template resolution — `SlackGoGoGo.Workflow.Template`

Resolves `{{ expr }}` in option strings against the run-time `Context`:

- `{{ count }}` → `results[:count]`, else `vars[:count]`, else `""`.
- `{{ results.foo }}` / `{{ vars.bar }}` → `get_in(results, [:foo])` / `get_in(vars, [:bar])`.
- Whitespace inside braces is trimmed; multiple placeholders per string are supported.
- Values are stringified via `to_string/1` when `String.Chars` is implemented, else
  `inspect/1` (so `{{ messages }}` still works).

```elixir
@spec resolve(String.t(), Context.t()) :: String.t()
def resolve(string, ctx)

@spec resolve_options(map(), Context.t()) :: map()
def resolve_options(options, ctx)
```

`resolve_options/2` walks `options` and resolves **string leaves only**: it recurses
into maps, keyword lists, and lists, but leaves structs (`%Regex{}`, `%Rule{}`,
`%Message{}`) and non-strings untouched.

---

## 5. Mutex — `SlackGoGoGo.Workflow.Lock`

Per-workflow exclusion using OTP's `:global.trans/2` (crash-safe: the lock is released
if the holder dies; no GenServer/ETS to supervise).

```elixir
defmodule SlackGoGoGo.Workflow.Lock do
  @doc "Runs fun under an exclusive per-name lock."
  @spec run_exclusive(term(), (-> term())) :: {:ok, term()} | {:error, :already_running}
  def run_exclusive(name, fun) when is_function(fun, 0) do
    case :global.trans({__MODULE__, name}, fn -> {:ok, fun.()} end) do
      :aborted -> {:error, :already_running}
      {:ok, result} -> {:ok, result}
    end
  end
end
```

---

## 6. Runner — `SlackGoGoGo.Workflow.Runner`

### 6.1 Report structs

```elixir
defmodule SlackGoGoGo.Workflow.Runner.StepReport do
  defstruct name: nil, type: nil, status: :ok, duration_ms: nil, error: nil
end

defmodule SlackGoGoGo.Workflow.Runner.Report do
  defstruct workflow: nil,       # String name
            run_id: nil,
            status: :ok,         # :ok | :error
            started_at: nil,     # DateTime
            finished_at: nil,    # DateTime
            duration_ms: nil,
            steps: [],           # [StepReport]
            error: nil,          # {step_name, reason} | nil
            results: %{},        # final Context.results
            messages_count: 0
end
```

### 6.2 `run/2`

```elixir
@spec run(Workflow.t(), keyword()) :: {:ok, Report.t()} | {:error, Report.t()}
def run(%Workflow{} = workflow, opts \\ []) do
  run_id = opts[:run_id] || Base.encode16(:crypto.strong_rand_bytes(8))
  ctx = Context.new(
    workflow: workflow,
    vars: Map.merge(workflow.vars, opts[:vars] || %{}),
    dry_run: opts[:dry_run] || false,
    run_id: run_id
  )
  started = System.monotonic_time(:millisecond)

  {final_ctx, step_reports, halted} =
    Enum.reduce_while(workflow.steps, {ctx, [], nil}, fn spec, {acc, reports, _} ->
      options = Template.resolve_options(spec.options, acc)
      module = Step.resolve!(spec.type)
      t0 = System.monotonic_time(:millisecond)

      case module.run(acc, options) do
        {:ok, acc2} ->
          report = %StepReport{name: spec.name, type: spec.type, status: :ok,
                               duration_ms: System.monotonic_time(:millisecond) - t0}
          {:cont, {acc2, reports ++ [report], nil}}

        {:error, reason} ->
          on_error = Map.get(options, :on_error, :halt)
          report = %StepReport{name: spec.name, type: spec.type, status: :error,
                               duration_ms: System.monotonic_time(:millisecond) - t0,
                               error: reason}
          if on_error == :continue,
            do: {:cont, {acc, reports ++ [report], nil}},
            else: {:halt, {acc, reports ++ [report], {spec.name, reason}}}
      end
    end)

  build_report(workflow, run_id, started, final_ctx, step_reports, halted)
end
```

`build_report/6` sets `status: :ok` (or `:error` when `halted`), `duration_ms`,
`results`, `messages_count`, and logs a one-line summary (name, run_id, duration,
status). Returns `{:ok, report}` when `halted == nil`, else `{:error, report}`.

### 6.3 `run_locked/2`

```elixir
@spec run_locked(Workflow.t(), keyword()) ::
        {:ok, Report.t()} | {:error, Report.t()} | {:error, :already_running}
def run_locked(%Workflow{} = workflow, opts \\ []) do
  case Lock.run_exclusive(workflow.name, fn -> run(workflow, opts) end) do
    {:ok, result} -> result
    {:error, :already_running} = e -> e
  end
end
```

The scheduler (M6) and CLI (M7) call `run_locked/2`; tests call `run/2` directly to
avoid lock interference.

---

## 7. Tasks (ordered)

1. `Workflow` + `StepSpec` + `step/3` + `new/1` + `validate/1` + `validate!/1` +
   tests (unknown type, duplicate name, empty steps, option-schema default fill).
2. `Template` (`resolve/2`, `resolve_options/2`) + tests (count, dotted paths,
   missing key → `""`, structs left untouched, nested maps/keyword lists).
3. `Lock` (`run_exclusive/2`) + tests (exclusive run; busy → `:already_running`;
   released after the fun, even on raise).
4. `Runner` + `Report`/`StepReport` + `run/2` + `run_locked/2`.
5. Integration tests over `ClientCase`/`FakeClient`:
   - **scenario 1** (`react-and-forward`): fetch → filter(`has_reaction("eyes")`) →
     add `white_check_mark` → post summary; assert recorded `FakeClient` calls in
     order, `results[:count]`, `results[:reactions_added]`, and the templated
     `"Tagged {{ count }} …"` text resolved.
   - **scenario 2** (`tag-missing-done`): fetch with `resolve_thread_roots: true` →
     filter(`all_of([thread_root_matches(~r/migration/i), missing_reaction("done")])`)
     → add `done`; assert the reply-without-`:done:` is reacted, the others are not.
   - **error-halt**: fake `:conversations_history` → `{:error, _}`; assert
     `{:error, %Report{status: :error}}`, the halting step's name, and that later
     steps never ran.
   - **`on_error: :continue`**: a failing step with `on_error: :continue` records the
     error but the run completes with `status: :ok`.
   - **dry-run**: `dry_run: true` → zero Slack write calls (`FakeClient.calls/1` ==
     `[]` for the write methods).

---

## 8. Verification / acceptance criteria

- [ ] `mix test` green, including both article scenarios and the error-halt /
      `on_error: :continue` / dry-run cases.
- [ ] `Runner.run/2` returns a `%Report{}` with `steps` (per-step timing), `results`,
      `messages_count`, and `status`.
- [ ] Fail-fast halts on a step `{:error, _}` unless that step's `on_error` is
      `:continue`.
- [ ] `{{ count }}` / `{{ results.<name> }}` resolve against the live context.
- [ ] `run_locked/2` returns `{:error, :already_running}` while the same workflow runs.
- [ ] `Workflow.validate!/1` rejects unknown types / duplicate names / bad options.
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 9. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| `on_error` already lives in `options` (M3 `common_options`) | Runner reads `options[:on_error]` (default `:halt`) after template resolution; no separate field. |
| Template must not mangle `%Rule{}`/`%Regex{}` args | `resolve_options/2` recurses only into plain maps/lists/keyword lists and resolves string leaves; structs pass through. |
| Lock robustness | `:global.trans/2` releases on holder death and needs no supervision; single-node use is fine for a personal bot. |
| `run/2` vs `run_locked/2` | `run/2` is lock-free (tests, nested use); `run_locked/2` is the public entrypoint for scheduler/CLI. |
| Wall-clock vs monotonic timing | `started_at`/`finished_at` are `DateTime.utc_now()`; per-step and total `duration_ms` use `System.monotonic_time/1`. |
| `schedule` field | Stored now, interpreted by M6; M4 ignores it. |
| Normalisation | `validate!/1` returns the workflow with option defaults applied, so the runner never sees partial options. |

## 10. Exit

M4 is **done** when every box in §8 is ticked. M5 (DSL + config loader) then turns
`.exs` files into these validated `%Workflow{}` structs and feeds them to
`Runner.run_locked/2`.
