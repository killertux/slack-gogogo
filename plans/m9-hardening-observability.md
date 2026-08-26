# M9 — Hardening & observability

**Milestone objective:** production-grade edges from the article's lessons —
structured, secret-redacting logging; token-expiry detection with an actionable
message; live rate-limit/pagination tuning; `X-Slack-No-Retry` on write calls; and
emoji-name validation before `reactions.add`.

**Parent milestone:** `PLAN.md` → M9.

**Scope boundaries:** no new features — only hardening of what M1–M8 built. No new
runtime dependencies (Elixir's `:logger` + `Config` suffice).

---

## 1. Current state (verified against the code) — gap analysis

| PLAN item | Status today | M9 work |
|-----------|--------------|---------|
| Structured logging (workflow/step/duration/error) | Ad-hoc `Logger.info/warn`; no metadata, no central redaction | Add Logger metadata + a redacting formatter |
| Token expiry + actionable restart message | `Auth` validates **once** at boot; no re-check | Periodic re-validation + actionable log + reactive trigger |
| Rate-limit knobs (QPS/burst) | `rate`/`burst` config-driven (`RateLimiter`, `ReqClient`) | Add env overrides + document |
| Pagination ceiling | `max_pages` **hardcoded** in `Pagination` (`@default_max_pages 50`) — config's `max_pages` is dead | Wire it to config + env override + truncated warning |
| `X-Slack-No-Retry` on safe calls | not sent | Add header on write methods |
| Emoji-name validation | none (`AddReaction` sends the raw string) | Validate + normalize before `reactions.add` |
| dialyzer/credo clean | per-milestone | final pass |

---

## 2. Deliverables (files that exist when M9 is done)

```
lib/slack_go_go_go/logging.ex                    # SlackGoGoGo.Logging (redact) + .Formatter
lib/slack_go_go_go/slack/emoji.ex                # SlackGoGoGo.Slack.Emoji (validate/normalize)
lib/slack_go_go_go/slack/auth.ex                 # (mod) revalidate + actionable message
lib/slack_go_go_go/slack/req_client.ex           # (mod) X-Slack-No-Retry + invalid_auth trigger
lib/slack_go_go_go/slack/pagination.ex           # (mod) default_max_pages reads config
lib/slack_go_go_go/slack/api.ex                  # (mod) truncated warning
lib/slack_go_go_go/steps/slack/add_reaction.ex   # (mod) emoji validation
lib/slack_go_go_go/steps/slack/remove_reaction.ex# (mod) emoji validation
lib/slack_go_go_go/workflow/runner.ex            # (mod) Logger metadata + step timing
config/config.exs                                # (mod) logger formatter; drop dead max_pages
config/runtime.exs                               # (mod) env-tunable knobs
lib/mix/tasks/slack_go_go_go.ping.ex             # (mod) delegate instructions to Auth
test/slack_go_go_go/logging_test.exs
test/slack_go_go_go/slack/emoji_test.exs
test/slack_go_go_go/slack/auth_test.exs          # (ext) revalidate/expiry
test/slack_go_go_go/slack/client_test.exs        # (ext) X-Slack-No-Retry header
test/slack_go_go_go/slack/pagination_test.exs    # (ext) config-driven max_pages
test/slack_go_go_go/steps/slack/add_reaction_test.exs  # (ext) invalid emoji
```

---

## 3. Structured, redacting logging

### 3.1 `SlackGoGoGo.Logging`

```elixir
defmodule SlackGoGoGo.Logging do
  @redact_regex ~r/xox[a-z]-[A-Za-z0-9._-]+/
  @spec redact(String.t()) :: String.t()
  def redact(string) when is_binary(string),
    do: Regex.replace(@redact_regex, string, "[redacted]")
end
```

`SlackGoGoGo.CLI.redact/1` delegates here (keeps the CLI API stable; one redaction
source of truth). Add `SlackGoGoGo.Logging.Formatter`:

```elixir
defmodule SlackGoGoGo.Logging.Formatter do
  # (verify the exact Logger 1.17 formatter contract at implementation time)
  def format(event, config) do
    event
    |> Logger.Formatter.format(config)
    |> IO.iodata_to_binary()
    |> SlackGoGoGo.Logging.redact()
    |> then(&[&1, "\n"])
  end
end
```

Wire it in `config/config.exs`:

```elixir
config :logger, :default_handler,
  formatter: {SlackGoGoGo.Logging.Formatter, %{}}
```

(Use `:default_handler` on Elixir 1.15+; the formatter runs for every message, so no
`xox[a-z]-` token can reach the log output.)

### 3.2 Runner metadata

`Runner.run/2` sets process metadata for the run and logs per-step timing:

```elixir
Logger.metadata(workflow: workflow.name, run_id: run_id)
# ... reduce steps; in run_step/3 add a debug line with step/type/duration/status ...
Logger.metadata(workflow: nil, run_id: nil)   # restore (in an after, so a halt restores too)
```

`log_summary/1` already logs at `:info`; with metadata the formatter renders
`workflow=… run_id=…`. Per-step lines go at `:debug` to avoid noise.

---

## 4. Token expiry detection

### 4.1 `Auth` periodic re-validation

- Config: `auth_revalidate_interval` (ms, default `300_000`).
- Refactor the boot-time `handle_continue(:validate, …)` into a shared
  `apply_validation/1`; call it from boot, from a periodic `:revalidate` message, and
  from a public `revalidate/0`.
- `init/1` schedules `Process.send_after(self(), :revalidate, interval)`; each
  `handle_info(:revalidate, …)` applies validation and re-schedules.
- `revalidate/0` (public) → `GenServer.call(__MODULE__, :revalidate)` → applies and
  returns the new status (CLI/test hook).

### 4.2 Actionable message

On an `invalid_auth` failure, log at `:error` with a how-to (not just "failed"):

```
Logger.error("Slack token is invalid or expired — re-export the token and restart.\n" <>
             Auth.instructions())
```

- Extract the existing `instructions/0` from `Mix.Tasks.SlackGoGoGo.Ping` into
  `SlackGoGoGo.Slack.Auth.instructions/0` (public) and have `ping` delegate to it, so
  the message is identical everywhere.
- Distinguish `invalid_auth` (expired/revoked → actionable) from network errors
  (transient → "will re-check on the next interval").

### 4.3 Reactive trigger

`ReqClient` on an `:invalid_auth` Slack error fires `Auth.notify_invalid_auth/0`
(a `GenServer.cast` → immediate re-validation + the actionable log), so a failing
request surfaces expiry right away instead of waiting for the periodic tick.

---

## 5. Rate-limit + pagination knobs

- **Fix the dead knob:** `Pagination.default_max_pages/0` becomes
  `Slack.config(:max_pages, 50)` (today it returns a hardcoded `@default_max_pages`).
- Move `rate`/`burst`/`max_retries`/`max_pages`/`auth_revalidate_interval` into
  `config/runtime.exs` as env-overridable (with `parse_int_or/2` / `parse_float_or/2`
  helpers), and remove the now-duplicated `rate`/`burst`/`max_retries`/`max_pages`
  from `config/config.exs` (keep `base_url`, `timeout`, `workflows_dir`):

```elixir
config :slack_go_go_go, :slack,
  rate: env_float("SLACK_RATE", 1.0),
  burst: env_int("SLACK_BURST", 3),
  max_retries: env_int("SLACK_MAX_RETRIES", 3),
  max_pages: env_int("SLACK_MAX_PAGES", 50),
  auth_revalidate_interval: env_int("SLACK_AUTH_REVALIDATE_MS", 300_000)
```

- **Truncated warning:** `Api.history/2` and `Api.replies/3` currently discard the
  pagination meta; capture it and `Logger.warning/1` when `meta.truncated` is true
  ("result was truncated at max_pages — increase SLACK_MAX_PAGES to see all").

---

## 6. `X-Slack-No-Retry` on writes

In `ReqClient`, `request_headers/0` becomes `request_headers/1` (takes `method`):

```elixir
@no_retry_methods [:reactions_add, :reactions_remove, :chat_post_message]

defp request_headers(method) do
  headers = Auth.headers() |> Map.put("Content-Type", "application/json; charset=utf-8")
  if method in @no_retry_methods, do: Map.put(headers, "X-Slack-No-Retry", "1"), else: headers
end
```

Reads keep Slack's server-side retry; writes prefer fail-fast (our own
backoff/`Retry-After` still applies client-side).

---

## 7. Emoji-name validation

```elixir
defmodule SlackGoGoGo.Slack.Emoji do
  @valid ~r/^[a-z0-9_+\-]+$/

  @spec valid_name?(term()) :: boolean()
  def valid_name?(name) when is_binary(name), do: Regex.match?(@valid, name)
  def valid_name?(_), do: false

  # Slack accepts `:name:`; our `has_reaction` matches bare names, so strip colons.
  @spec normalize(String.t()) :: String.t()
  def normalize(":" <> rest) do
    if String.ends_with?(rest, ":"), do: String.trim_trailing(rest, ":"), else: ":" <> rest
  end

  def normalize(name), do: name
end
```

`AddReaction.run/2` / `RemoveReaction.run/2` validate **before** the loop:

```elixir
def run(%Context{} = ctx, opts) do
  reaction = Emoji.normalize(opts[:reaction])

  if Emoji.valid_name?(reaction) do
    # ... existing loop, sending the *bare* reaction ...
  else
    {:error, {:invalid_emoji, opts[:reaction]}}
  end
end
```

An invalid emoji is a config error, so the step fails fast (`{:error}`) with a clear
`{step_name, {:invalid_emoji, name}}` in the run report rather than a Slack
`invalid_name` after partial writes.

---

## 8. Tasks (ordered)

1. `SlackGoGoGo.Logging` + `Formatter` + config wiring; `CLI.redact/1` delegates;
   `logging_test.exs` (redact regex; formatter smoke via `capture_log`).
2. Runner metadata + per-step debug timing; extend `runner_test.exs`.
3. `Auth` re-validation + `instructions/0` + `revalidate/0` + `notify_invalid_auth/0`;
   update `ping`; extend `auth_test.exs`.
4. `ReqClient`: `X-Slack-No-Retry` header + `invalid_auth` trigger; extend
   `client_test.exs` (assert header on writes, absent on reads).
5. `Pagination.default_max_pages/0` reads config; `Api` truncated warning; runtime
   env knobs; extend `pagination_test.exs`/`api_test.exs`.
6. `SlackGoGoGo.Slack.Emoji` + step validation; `emoji_test.exs` + extend
   `add_reaction_test.exs`/`remove_reaction_test.exs`.
7. `mix dialyzer` + `mix credo --strict` clean.

---

## 9. Verification / acceptance criteria

- [ ] `mix test` green, incl. the new logging/emoji/auth/client/pagination cases.
- [ ] No `xox[a-z]-` token appears in any log output (asserted via the formatter test).
- [ ] Invalid emoji names fail the step with `{:error, {:invalid_emoji, _}}`; `:name:`
      is normalised to the bare name.
- [ ] Write methods send `X-Slack-No-Retry: 1`; reads do not.
- [ ] `max_pages`/`rate`/`burst`/`max_retries` are env-tunable and actually applied
      (`max_pages` is no longer hardcoded).
- [ ] An expired/revoked token triggers the actionable message (boot, periodic, and
      reactive paths).
- [ ] `mix dialyzer` and `mix credo --strict` clean; `mix format --check-formatted`.
- [ ] **Manual smoke test (real session, dry-run):** `mix slack_go_go_go.start` with a
      `since: :last_run` workflow survives several cron ticks (rate-limited, no token
      leakage in logs), a kill+restart resumes from `state.dets` without duplicating
      work, and replacing the token with an invalid one yields the actionable message
      within one re-validation interval.

---

## 10. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| Custom Logger formatter contract differs across Elixir versions | Verify the 1.17 `:default_handler` formatter shape at implementation; keep `redact/1` pure (formatter is thin). |
| Periodic `auth.test` adds API traffic | Default interval 5 min, env-tunable; `auth.test` is one lightweight call. |
| `invalid_auth` trigger from `ReqClient` could recurse | It's a fire-and-forget `cast` to `Auth` (which never calls `ReqClient` back), so no loop. |
| Emoji normalization changes the sent value | Only strips surrounding colons; bare names are already what `has_reaction` compares. |
| `max_pages` config is currently dead | Fixed as part of M9 (real bug, not just hardening). |
| No new deps | `:logger` + `Config` only; if JSON/telemetry observability is later wanted, add `telemetry` separately. |

## 11. Exit

M9 is **done** when every box in §9 is ticked, including the real-session dry-run
smoke test surviving rate limits, token checks, and a restart without duplicating
work.
