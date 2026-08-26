# M7 — CLI

**Milestone objective:** operate the bot from the terminal — `validate`, `list`,
`run <name> [--dry-run]`, and `start`, alongside the existing `ping` (M1). Pretty
table output and token redaction everywhere.

**Parent milestone:** `PLAN.md` → M7.

**Scope boundaries:** no new engine logic — every task is a thin wrapper over the
M5/M6 surface (`Config.load/1`, `Scheduler`, `Runner.run_locked/2`). Formatting lives
in a pure `SlackGoGoGo.CLI` helper so it is unit-testable. The real `workflows/`
examples remain M8.

---

## 1. Prerequisites (verified against the code)

- `SlackGoGoGo.Config.load/1` → `{:ok, %{name => %Workflow{}}} | {:error, [Error]}`;
  `Config.load!/1`, `Config.format_errors/1`.
- `SlackGoGoGo.Workflow.Scheduler.status/0` → `%{workflows: map, jobs: [name], errors: [Error]}`;
  `run_now/1`; `reload/0`.
- `SlackGoGoGo.Workflow.Runner.run_locked/2` → `{:ok, %Report{}} | {:error, %Report{}} | {:error, :already_running}`.
- Existing task `Mix.Tasks.SlackGoGoGo.Ping` (`lib/mix/tasks/slack_go_go_go.ping.ex`)
  — the reference pattern (`Application.ensure_all_started`, `Mix.shell().info`).
- App tree starts `RateLimiter, Auth, TaskSupervisor, State, Quantum, Scheduler` on
  `ensure_all_started`.

---

## 2. Deliverables (files that exist when M7 is done)

```
lib/slack_go_go_go/cli.ex                          # SlackGoGoGo.CLI (format + redact)
lib/mix/tasks/slack_go_go_go.validate.ex
lib/mix/tasks/slack_go_go_go.list.ex
lib/mix/tasks/slack_go_go_go.run.ex
lib/mix/tasks/slack_go_go_go.start.ex
test/slack_go_go_go/cli_test.exs
test/slack_go_go_go/mix_tasks_test.exs            # light task smoke tests
```

(`ping` already exists; untouched.)

---

## 3. `SlackGoGoGo.CLI` (pure, testable)

```elixir
defmodule SlackGoGoGo.CLI do
  @doc "Aligns headers + rows into fixed-width columns."
  @spec format_table([String.t()], [[String.t()]]) :: String.t()
  def format_table(headers, rows)

  @doc "Renders a %Runner.Report{} as a human-readable block."
  @spec format_report(SlackGoGoGo.Workflow.Runner.Report.t()) :: String.t()
  def format_report(report)

  @doc "Renders Scheduler.status/0 into a workflow table + scheduled jobs + errors."
  @spec format_status(map()) :: String.t()
  def format_status(status)

  @doc "Scrubs Slack tokens/cookies from any output."
  @spec redact(String.t()) :: String.t()
  def redact(string)   # ~r/xox[a-z]-[A-Za-z0-9._-]+/ -> "[redacted]"
end
```

- `format_table/2` computes per-column widths with `String.pad_trailing/2` and joins
  with two spaces; returns a string (tasks print it via `Mix.shell().info/1`).
- `format_report/1` prints workflow, status, `run_id`, `duration_ms`, a per-step
  table (`name | type | status | duration_ms | error`), and `results`.
- `redact/1` covers `xoxc-*`, `xoxd-*`, `xoxb-*`, `xoxp-*` (the `d=xoxd-…` cookie
  value included), so no secret ever reaches the terminal.

---

## 4. Tasks

### 4.1 `mix slack_go_go_go.validate [--dir PATH]`

No app start — pure load (config is populated by Mix without booting the app):

```elixir
defmodule Mix.Tasks.SlackGoGoGo.Validate do
  use Mix.Task
  @shortdoc "Validate all workflow .exs files"

  @impl true
  def run(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [dir: :string])

    case SlackGoGoGo.Config.load(workflows_dir: opts[:dir]) do
      {:ok, map} ->
        Mix.shell().info("OK: #{map_size(map)} workflow(s) loaded")
        Mix.shell().info(SlackGoGoGo.CLI.format_status(%{workflows: map, jobs: [], errors: []}))

      {:error, errors} ->
        Mix.raise(SlackGoGoGo.Config.format_errors(errors))
    end
  end
end
```

- Errors use `Mix.raise/1` (idiomatic, exits non-zero, and is `assert_raise`-testable)
  rather than `System.halt/1`.
- `--dir` defaults to the configured `:workflows_dir` (pass `workflows_dir: nil` to
  `Config.load/1`).

### 4.2 `mix slack_go_go_go.list`

Boots the app (which loads the configured dir into the `Scheduler`) and prints its
snapshot:

```elixir
def run(_args) do
  {:ok, _} = Application.ensure_all_started(:slack_go_go_go)
  Mix.shell().info(SlackGoGoGo.CLI.format_status(SlackGoGoGo.Workflow.Scheduler.status()))
end
```

Output: a `NAME | SCHEDULE | ENABLED` table, the list of registered cron jobs, and
any load errors (redacted).

### 4.3 `mix slack_go_go_go.run NAME [--dry-run] [--dir PATH]`

```elixir
def run(args) do
  {opts, args, _} = OptionParser.parse(args, strict: [dry_run: :boolean, dir: :string])
  name = case args do [n] -> n; _ -> Mix.raise("usage: mix slack_go_go_go.run NAME [--dry-run]") end

  {:ok, _} = Application.ensure_all_started(:slack_go_go_go)
  workflows = SlackGoGoGo.Config.load!(workflows_dir: opts[:dir])

  case Map.fetch(workflows, name) do
    :error ->
      Mix.raise("unknown workflow #{inspect(name)} (known: #{inspect(Map.keys(workflows))})")

    {:ok, wf} ->
      result = SlackGoGoGo.Workflow.Runner.run_locked(wf, dry_run: opts[:dry_run] || false)

      case result do
        {:ok, report} -> Mix.shell().info(SlackGoGoGo.CLI.format_report(report))
        {:error, :already_running} -> Mix.raise("workflow #{name} is already running")
        {:error, report} -> Mix.shell().info(SlackGoGoGo.CLI.format_report(report)); Mix.raise("workflow #{name} failed")
      end
  end
end
```

- Fresh `Config.load!` (supports `--dir`, picks up file edits without a `reload`).
- `--dry-run` forwards to `Runner.run_locked/2`; all output through `CLI.redact/1`.

### 4.4 `mix slack_go_go_go.start`

Boots the app and blocks so the scheduler keeps running:

```elixir
def run(_args) do
  {:ok, _} = Application.ensure_all_started(:slack_go_go_go)
  status = SlackGoGoGo.Workflow.Scheduler.status()
  Mix.shell().info("scheduler started — #{length(status.jobs)} job(s): #{Enum.join(status.jobs, ", ")}")
  Process.sleep(:infinity)
end
```

(Equivalent to `mix run --no-halt`, but self-describing.)

---

## 5. Output sketch

```
$ mix slack_go_go_go.list
NAME                 SCHEDULE          ENABLED
react-and-forward    */15 * * * *      true
tag-missing-done     0 * * * *         true
scheduled jobs: react-and-forward, tag-missing-done

$ mix slack_go_go_go.run react-and-forward --dry-run
workflow: react-and-forward
status:   ok
duration: 37ms
steps:
  fetch_my_recent  :slack_fetch_messages   ok    12ms
  only_eyed        :filter                 ok     1ms
  tag_them         :slack_add_reaction     ok     0ms   (dry-run)
  summarize        :slack_post_message     ok     0ms   (dry-run)
results: count=20, reactions_added=20
```

---

## 6. Tasks (ordered)

1. `SlackGoGoGo.CLI` (`format_table`, `format_report`, `format_status`, `redact`) +
   `cli_test.exs`.
2. `Mix.Tasks.SlackGoGoGo.Validate`.
3. `Mix.Tasks.SlackGoGoGo.List`.
4. `Mix.Tasks.SlackGoGoGo.Run`.
5. `Mix.Tasks.SlackGoGoGo.Start`.
6. `mix_tasks_test.exs` — light smoke tests via `Mix.Task.rerun/1` + `ExUnit.CaptureIO`:
   - `validate` on the valid fixtures dir → `:ok` output; on the invalid dir →
     `assert_raise Mix.Error` whose message contains the file names.
   - `list` → output contains the workflow names/schedules.
   - `run NAME --dry-run` (against a fixture dir, `ClientCase` fake) → report printed,
     zero Slack writes.
   - `redact` scrubs `xoxc-…`/`xoxd-…`/`xoxb-…`.

---

## 7. Verification / acceptance criteria

- [ ] `mix test` green; `CLI` and the light task tests pass.
- [ ] `mix slack_go_go_go.validate` exits 0 on valid fixtures, non-zero listing every
      error on invalid fixtures.
- [ ] `mix slack_go_go_go.list` prints name/schedule/enabled plus scheduled jobs.
- [ ] `mix slack_go_go_go.run <name>` runs and prints a structured report;
      `--dry-run` performs zero Slack writes.
- [ ] `mix slack_go_go_go.start` starts the scheduler and stays alive.
- [ ] `mix slack_go_go_go.ping` (M1) still works.
- [ ] All terminal output is redacted (no `xox[a-z]-` tokens).
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 8. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| `System.halt` makes tasks untestable | New tasks use `Mix.raise/1` (exits 1, `assert_raise`-able). `ping` left as-is. |
| `run` boots the whole tree (incl. scheduler/Quantum) | Accepted: `ensure_all_started` matches `ping`; the per-workflow lock makes a concurrent cron tick harmless. |
| `run` re-loads config instead of reusing the scheduler's map | Fresh `Config.load!` supports `--dir` and picks up file edits; the extra eval is negligible for a one-shot command. |
| No table library in deps | Hand-rolled `CLI.format_table/2` (padding-based); no new dependency. |
| Long-running `start` | `Process.sleep(:infinity)` after boot (documented; `mix run --no-halt` is the alternative). |
| Secret leakage | Every task routes through `CLI.redact/1`; redaction is regex-based over `xox[a-z]-`. |
| Empty `workflows/` (M8 not yet written) | `validate`/`list`/`run` degrade gracefully ("0 workflows"/"unknown workflow"); M8 fills the dir. |

## 9. Exit

M7 is **done** when every box in §7 is ticked. M8 (examples + README) then makes the
whole thing usable end-to-end with the two article scenarios as real `workflows/*.exs`.
