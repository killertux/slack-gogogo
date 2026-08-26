# SlackGoGoGo — Implementation Plan

Milestones are ordered so each one ends in a runnable, testable increment. Roughly
bottom-up: transport → rules → steps → workflows → config → scheduling → hardening.

---

## M0 — Scaffold & tooling

**Goal:** a compiling OTP app with deps and a supervision tree.

- [ ] `mix new slack_go_go_go --sup` (or `mix new . --app slack_go_go_go --sup` in this repo).
- [ ] Add deps: `req`, `jason`, `quantum`, `nimble_options`
      (+ dev: `credo`, `dialyxir`, `stream_data`).
- [ ] `config/config.exs` + `config/runtime.exs` skeletons.
- [ ] `Application` supervision tree with the children stubbed.
- [ ] Local loop: `mix test`, `mix credo --strict`, `mix dialyzer`.

**Done when:** `mix test` green on a placeholder test; `mix format --check-formatted`
passes.

---

## M1 — Slack client (transport layer)

**Goal:** authenticate and talk to Slack from Elixir.

- [ ] `SlackGoGoGo.Slack.Auth`: load `SLACK_SESSION_TOKEN` / `SLACK_SESSION_COOKIE`
      (and optional `SLACK_BOT_TOKEN`), validate via `auth.test`, resolve `:me` id.
- [ ] `SlackGoGoGo.Slack.Client` behaviour + Req implementation; correct headers in both modes.
- [ ] `SlackGoGoGo.Slack.Api`: `auth.test`, `users.info`, `conversations.history`,
      `conversations.replies`, `reactions.add/remove`, `chat.postMessage`.
- [ ] `SlackGoGoGo.Slack.Pagination`: cursor draining with `max_pages`.
- [ ] Retry/backoff + `Retry-After` handling; a minimal rate limiter.
- [ ] Normalise payloads into `%SlackGoGoGo.Message{}`.

**Done when:** a `mix slack_go_go_go.ping` task prints the authenticated user id against
the real Slack session, and unit tests cover request shape via a plug test adapter.

---

## M2 — Rule engine

**Goal:** the heart of the system — composable, data-driven predicates.

- [ ] `SlackGoGoGo.Rules.Rule` AST + `eval/3`.
- [ ] Combinators `all_of` / `any_of` / `none_of`.
- [ ] Leaf predicates: `has_reaction`, `missing_reaction`, `text_matches`,
      `thread_root_matches`, `author_is`, `is_thread_root`, `newer_than`,
      `older_than`, `in_channel`.
- [ ] `:me` / channel-name resolution in predicates.
- [ ] `thread_root_matches` resolution (inline root vs. batched `conversations.replies`).
- [ ] Unit + `stream_data` property tests.

**Done when:** both article scenarios are expressible as `%Rule{}` structs and pass
property/unit tests over fixture messages.

---

## M3 — Step framework + built-in steps

**Goal:** the extensible step system.

- [ ] `SlackGoGoGo.Workflow.Step` behaviour (`run/2`, `schema/0`) + registry + `resolve!/1`.
- [ ] `SlackGoGoGo.Workflow.Context` struct.
- [ ] Sources: `:slack_fetch_messages`, `:slack_fetch_thread_replies`.
- [ ] Filters: `:filter`.
- [ ] Actions: `:slack_add_reaction`, `:slack_remove_reaction`,
      `:slack_post_message`, `:slack_reply_in_thread`, `:http_request`, `:log`.
- [ ] Transforms: `:transform` (compute `results`, e.g. `count`).
- [ ] `dry_run` handling on every action step.
- [ ] `on_error: :continue | :halt` per step.

**Done when:** each step is unit-tested against the fake client; dry-run provably
emits zero Slack write calls.

---

## M4 — Workflow runner

**Goal:** execute a `%Workflow{}` end-to-end.

- [ ] `SlackGoGoGo.Workflow.Workflow` struct + validation.
- [ ] `SlackGoGoGo.Workflow.Runner.run/2`: sequential reduce, fail-fast, timing + report.
- [ ] Runtime template resolution (`{{ count }}`, `{{ results.<name> }}`).
- [ ] Per-workflow mutex (prevent overlapping runs).
- [ ] Integration tests: both example workflows over the fake client, including an
      error-halting case.

**Done when:** `Runner.run/2` returns a structured report (counts, timings, errors)
for both examples, verified in tests.

---

## M5 — DSL + config loader (`.exs` → AST)

**Goal:** turn `.exs` scripts into validated workflows.

- [ ] `SlackGoGoGo.DSL`: `workflow/2` macro, `step/3`, `filter/2`, and the rule
      builders (`has_reaction/1`, `all_of/1`, …) that construct `%Rule{}` structs.
- [ ] `SlackGoGoGo.Config` loader: glob `workflows/*.exs`, `Code.eval_file`, validate, compile.
- [ ] `nimble_options` schemas for steps + rules (fail fast at load).
- [ ] Runtime `{{ ... }}` template pass.
- [ ] Clear, file+line-aware error messages.
- [ ] Table tests for valid/invalid configs and DSL→struct fidelity.

**Done when:** a bad workflow file produces a precise load error before the app runs;
the two examples load cleanly and evaluate to the expected `%Workflow{}`.

---

## M6 — Scheduler + state store

**Goal:** run periodically, without duplicating work.

- [ ] `SlackGoGoGo.Workflow.Scheduler`: register Quantum cron jobs for enabled workflows.
- [ ] `Task.Supervisor` execution + per-workflow mutex.
- [ ] `SlackGoGoGo.Workflow.State`: ETS + DETS-backed cursor store (`last_run_at`, high-water
      mark `ts`, processed message ids).
- [ ] Wire cursor usage into `:slack_fetch_messages` (`since: :last_run` support).

**Done when:** an enabled workflow fires on its cron, updates its cursor, and skips
already-processed messages on the next run (asserted in tests with a controllable
clock).

---

## M7 — CLI

**Goal:** operate the system from the terminal.

- [ ] `mix slack_go_go_go.ping` (M1), `slack_go_go_go.list`, `slack_go_go_go.validate`,
      `slack_go_go_go.run <name> [--dry-run]`, `slack_go_go_go.start`.
- [ ] Pretty table output for list/report.
- [ ] Token redaction in all output.

**Done when:** the full lifecycle — validate → list → dry-run → run → start — works
from the CLI against the fake client and the real session.

---

## M8 — Example workflows + documentation

**Goal:** make it usable day one.

- [ ] `react_and_forward.exs` (scenario 1).
- [ ] `tag_missing_thread_reaction.exs` (scenario 2).
- [ ] `README.md`: token extraction, DSL reference, CLI, safety notes.
- [ ] Step/rule builder reference table (auto-generated or hand-maintained).

**Done when:** a new user can reproduce both scenarios by copy-pasting the `.exs`
config after reading the README.

---

## M9 — Hardening & observability

**Goal:** production-grade edges from the article's lessons.

- [ ] Structured logging (step, workflow, duration, error); redact secrets.
- [ ] Token expiry detection + actionable restart message.
- [ ] Rate-limit tuning knobs (QPS, burst) in config.
- [ ] Pagination ceiling + `X-Slack-No-Retry` on safe calls.
- [ ] Emoji-name validation before `reactions.add` (Slack's strict validation).
- [ ] `mix dialyzer` clean; credo clean.

**Done when:** long-running smoke test (real session, dry-run) survives rate limits,
token checks, and a restart without duplicating work.

---

## Suggested milestone order & parallelisation

- **Serial spine:** M0 → M1 → M2 → M3 → M4 → M5 → M6 → M7.
- **Parallelisable:** M2 (rules) and M1 (client) are independent; M8 (docs) can be
  written alongside M5–M7; M9 is largely independent after M6.

## Definition of done (whole project)

1. Both article scenarios run via `.exs` config on a cron schedule.
2. Adding a new predicate or step requires no edits to the engine core.
3. Dry-run previews every Slack write.
4. Idempotent across restarts (cursor + natural idempotency).
5. Token never appears in logs or committed files.
