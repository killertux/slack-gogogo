# M6 — Scheduler + state store

**Milestone objective:** run workflows periodically without duplicating work — a
`Scheduler` (GenServer) that loads workflows at boot and registers Quantum cron jobs,
a `State` store (ETS + DETS) holding per-workflow cursors, and `since: :last_run`
support in `:slack_fetch_messages` so delta workflows skip already-processed messages.

**Parent milestone:** `PLAN.md` → M6.

**Scope boundaries:** no CLI (M7), no real `workflows/` examples (M8), no
observability hardening (M9). The scheduler loads **once at boot** (a `reload/0` is a
small optional extra); cron *firing* is Quantum's job, and the deterministic
acceptance test drives the run via a manual `run_now/1`, not wall-clock waits.

---

## 1. Prerequisites (verified against the code)

- `SlackGoGoGo.Config.load/1` → `{:ok, %{name => %Workflow{}}} | {:error, [Error]}`;
  `Config.load!/1`, `Config.format_errors/1`.
- `%Workflow{}` fields `name` (String), `schedule` (String | nil), `enabled` (bool).
- `Runner.run/2` (lock-free) and `Runner.run_locked/2` (per-name `Lock`).
- `SlackGoGoGo.Slack.Api.history/2` currently passes only `limit`/`cursor` (needs
  `oldest`/`latest` added — §5).
- `application.ex` children: `RateLimiter`, `Auth` (+ `# M6: Scheduler` stub).
- `quantum` + `crontab` already in deps (M0).

---

## 2. Deliverables (files that exist when M6 is done)

```
lib/slack_go_go_go/workflow/
├── scheduler.ex          # SlackGoGoGo.Workflow.Scheduler (GenServer)
└── state.ex              # SlackGoGoGo.Workflow.State (GenServer, ETS + DETS)
lib/slack_go_go_go/slack/api.ex            # (modified) history oldest/latest
lib/slack_go_go_go/steps/slack/fetch_messages.ex  # (modified) since: :last_run
lib/slack_go_go_go/application.ex          # (modified) 4 new children
config/config.exs                          # (modified) Quantum + state config
test/slack_go_go_go/workflow/state_test.exs
test/slack_go_go_go/workflow/scheduler_test.exs
test/slack_go_go_go/steps/slack/fetch_messages_test.exs  # (extended) cursor cases
test/slack_go_go_go/slack/api_test.exs                   # (extended) oldest/latest
```

---

## 3. State store — `SlackGoGoGo.Workflow.State`

A supervised GenServer owning a public ETS table (fast reads) backed by a DETS file
(restart survival).

**Stored value** per workflow name:

```elixir
%{
  last_run_at: DateTime.t() | nil,   # informational
  high_water_ts: String.t() | nil,   # newest processed message ts (the cursor)
  processed: MapSet.t()              # exact per-message dedup (M9 consumer)
}
```

**API:**

```elixir
start_link(opts)                # opts: dets_path (default from config)
get(name)                       # {:ok, state_map} | :not_found
high_water_ts(name)             # String.t() | nil
put_high_water(name, ts)
last_run_at(name)               # DateTime.t() | nil
put_last_run_at(name, dt)
mark_processed(name, ts)
processed?(name, ts)            # boolean
reset(name)                     # test helper
```

**Lifecycle:** `init` opens (or creates) the DETS file, creates the named ETS table,
and loads DETS → ETS (`:dets.to_ets/2`). Every write does `:ets.insert` **and**
`:dets.insert` (write-through). Reads come from ETS. `terminate` closes DETS.

**Config** (`config/config.exs`):

```elixir
config :slack_go_go_go, :state, dets_path: "state.dets"   # cwd-relative default
```

Tests pass `start_link(dets_path: tmp_path)` to stay isolated.

---

## 4. Scheduler — `SlackGoGoGo.Workflow.Scheduler`

```elixir
defmodule SlackGoGoGo.Workflow.Scheduler do
  use GenServer
  @quantum SlackGoGoGo.Workflow.Quantum
  @task_sup SlackGoGoGo.TaskSupervisor
end
```

### 4.1 `init/1`

1. `Config.load(workflows_dir: dir)` (dir from `opts` or the `:workflows_dir` config).
2. On `{:error, errors}`: log every error at `:error`, keep an **empty** workflow map
   and expose the errors (the app does not crash-loop; `mix …validate` in M7 is the
   pre-flight check).
3. Register a Quantum job per workflow where `enabled and is_binary(schedule)`.

### 4.2 Job registration

```elixir
defp register_jobs(workflows) do
  Enum.each(workflows, fn {_name, %Workflow{} = wf} ->
    if wf.enabled and is_binary(wf.schedule) do
      cron = Crontab.CronExpression.Parser.parse!(wf.schedule)
      job = Quantum.Job.new(fn -> run_workflow(wf) end, name: wf.name, schedule: cron)
      Quantum.add_job(@quantum, job)
    end
  end)
end
```

(Confirm exact `Quantum.Job.new` / `Quantum.add_job` signatures against Quantum 3.5;
the shape is: cron string → `Crontab.CronExpression` → `Quantum.Job`.)

### 4.3 Execution (offloaded, overlap-safe)

```elixir
defp run_workflow(%Workflow{} = wf) do
  Task.Supervisor.start_child(@task_sup, fn -> Runner.run_locked(wf, []) end)
  :ok
end
```

- Offloaded to a `Task.Supervisor` so a slow run never blocks Quantum's ticker.
- `Runner.run_locked/2` reuses the M4 `Lock`, so a cron tick that overlaps a long run
  returns `{:error, :already_running}` instead of double-running.

### 4.4 Introspection + manual trigger

```elixir
status/0            # %{workflows: map, jobs: [name], errors: [Error.t()]}
run_now(name)       # deterministically run one workflow via TaskSupervisor (for tests/CLI)
reload/0            # (optional) re-load + re-register jobs
```

---

## 5. Cursor wiring

### 5.1 `SlackGoGoGo.Slack.Api.history/2` — add time window

Add `maybe_put("oldest", opts[:oldest])` and `maybe_put("latest", opts[:latest])` to
the `conversations.history` params (Slack's `oldest`/`latest` are `ts` bounds).

### 5.2 `FetchMessages` — `since: :last_run`

Extend the schema with `since: [type: {:in, [:last_run]}]`, `oldest: :string`,
`latest: :string`. In `run/2`:

```elixir
oldest = resolve_since(opts[:since], ctx) || opts[:oldest]
# → Api.history(channel, limit:, max_pages:, oldest:, latest:)

defp resolve_since(:last_run, ctx) do
  case Map.fetch(ctx.state, :high_water_ts) do
    {:ok, ts} -> ts                                  # test override / injected value
    :error -> State.high_water_ts(ctx.workflow.name) # live cursor
  end
end
defp resolve_since(_other, _ctx), do: nil
```

After a successful fetch, **advance the cursor**:

```elixir
defp maybe_advance_cursor(ctx, :last_run, messages) do
  case max_ts(messages) do
    nil -> ctx
    ts ->
      State.put_high_water(ctx.workflow.name, ts)
      State.put_last_run_at(ctx.workflow.name, DateTime.utc_now())
      Context.put_state(ctx, :high_water_ts, ts)
  end
end
defp maybe_advance_cursor(ctx, _since, _messages), do: ctx
```

- The cursor is based on message `ts` (epoch seconds) — **deterministic**, no wall
  clock in the skip logic; `last_run_at` is informational only.
- `ctx.state[:high_water_ts]` is the test seam: when present it short-circuits the
  `State` GenServer read, so cursor tests can run hermetically (and still seed
  `State` to assert the write-back when they want the full path).

---

## 6. `application.ex` + config

```elixir
children = [
  SlackGoGoGo.Slack.RateLimiter,
  SlackGoGoGo.Slack.Auth,
  {Task.Supervisor, name: SlackGoGoGo.TaskSupervisor},
  SlackGoGoGo.Workflow.State,
  {Quantum, name: SlackGoGoGo.Workflow.Quantum, otp_app: :slack_go_go_go},
  SlackGoGoGo.Workflow.Scheduler
]
```

`config/config.exs` adds:

```elixir
config :slack_go_go_go, SlackGoGoGo.Workflow.Quantum, crontab: []
config :slack_go_go_go, :state, dets_path: "state.dets"
```

Ordering matters: `Task.Supervisor`, `State`, and `Quantum` start before `Scheduler`
(which registers jobs against Quantum).

---

## 7. Tasks (ordered)

1. `Api.history/2` — pass `oldest`/`latest`; extend `api_test.exs`.
2. `SlackGoGoGo.Workflow.State` + `state_test.exs` (put/get, high-water, processed,
   and DETS survival: write → stop → restart on the same file → read back).
3. `FetchMessages` — `since: :last_run` + `oldest`/`latest`; extend
   `fetch_messages_test.exs` (seeded cursor read, `oldest` passed through, cursor
   advanced after fetch).
4. `application.ex` + `config.exs` children/config.
5. `SlackGoGoGo.Workflow.Scheduler` + `scheduler_test.exs`:
   - `jobs_for/1`-style pure logic: enabled+scheduled → registered; disabled or
     no-schedule → skipped.
   - `run_now/1` runs a workflow (via a started `Task.Supervisor` + `ClientCase`) and
     the FakeClient records the calls.
   - bad config dir → zero jobs + `errors/0` exposes each `Config.Error`.
6. Integration: seed `State` with `high_water_ts: "100.0"`; run a `since: :last_run`
   workflow (FakeClient returns messages with ts > 100.0); assert `oldest: "100.0"`
   was sent and `State.high_water_ts` advanced; re-run with FakeClient returning only
   older messages → nothing fetched (already-processed skipped).

---

## 8. Verification / acceptance criteria

- [ ] `mix test` green, including the cursor/skip integration and DETS-survival tests.
- [ ] An enabled workflow with a schedule registers a Quantum job; disabled or
      schedule-less workflows do not.
- [ ] `run_now/1` (and the cron path, which shares `run_workflow/1`) runs under the
      per-workflow lock, so overlapping ticks are skipped, not duplicated.
- [ ] `since: :last_run` fetches only messages newer than the stored high-water mark
      and advances it after a successful run — deterministically asserted with message
      `ts`, not wall clock.
- [ ] State survives a restart via DETS.
- [ ] A bad workflow file logs its errors and yields zero jobs (no crash loop).
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 9. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| `Config.load` is all-or-nothing | Scheduler logs errors and starts with zero jobs rather than crashing the tree; M7 `validate` is the pre-flight. |
| Cron firing is timing-flaky in tests | Deterministic path via `run_now/1` + `Runner.run_locked/2`; Quantum registration asserted, not timed. |
| `State` couples `FetchMessages` to a GenServer | Only when `since: :last_run` is set; `ctx.state[:high_water_ts]` is the hermetic test seam. |
| Cursor advances even if a later step fails | Accepted simplification for a personal bot; commit-on-success refinement deferred to M9. |
| DETS `processed` set grows unbounded | Kept available for exact dedup, but the high-water `ts` cursor is the primary mechanism; bounded/GC in M9. |
| Exact Quantum 3.5 API | Verify `Quantum.Job.new`/`add_job` and `Crontab.CronExpression.Parser.parse!` at implementation time. |
| DETS path | cwd-relative default (`state.dets`), overridable per-`start_link` for tests and via config in prod. |

## 10. Exit

M6 is **done** when every box in §8 is ticked. M7 (CLI) then exposes
`validate`/`list`/`run`/`start` over `Config.load/1`, `Scheduler`, and `Runner`.
