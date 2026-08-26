# M1 — Slack client (transport layer)

**Milestone objective:** authenticate to Slack from Elixir and expose a thin, typed
client over the Slack Web API: credential loading + `auth.test`, a `Client` behaviour
with a `Req` implementation, thin `Api` wrappers, cursor pagination, retry/backoff +
rate limiting, and a normalised `%Message{}` struct. A `mix slack_go_go_go.ping` task
proves the whole path against a real session.

**Parent milestone:** `PLAN.md` → M1.

**Namespace note:** the app was renamed to `slack_go_go_go` after M0; all docs
(this plan, `DESIGN.md`, `PLAN.md`) target the `SlackGoGoGo` namespace.

**Scope boundaries:** read/write *primitives* only. No rules (M2), no steps (M3), no
workflow runner (M4), no scheduler (M6). The client must not know anything about
workflows.

---

## 1. Prerequisites

- M0 complete (`mix test`, `mix credo --strict`, `mix dialyzer`, `mix format
  --check-formatted` all green).
- A Slack session token + cookie for the real-session acceptance test (§1.1).

### 1.1 Obtain the session credentials (once, manual)

From the article's approach — the desktop/browser app exposes your full-power session:

```text
xoxc token : JSON.parse(localStorage.localConfig_v2).teams[<team_id>].token
xoxd cookie: Application → Cookies → the cookie literally named `d`
```

Export them (never commit):

```bash
export SLACK_SESSION_TOKEN="xoxc-..."
export SLACK_SESSION_COOKIE="xoxd-..."
# optional official bot token (falls back to bot mode):
export SLACK_BOT_TOKEN="xoxb-..."
```

Auth priority (highest first): session token+cookie (`xoxc`+`xoxd`) → bot token
(`xoxb`). A future `xoxp` user token can be slotted in later without API changes.

---

## 2. Deliverables (files that exist when M1 is done)

```
lib/slack_go_go_go/
├── message.ex                       # %SlackGoGoGo.Message{} + normalizer
└── slack/
    ├── slack.ex                     # config accessors, client()/1
    ├── auth.ex                      # GenServer: credentials, auth.test, :me
    ├── client.ex                    # behaviour
    ├── req_client.ex                # Req implementation
    ├── api.ex                       # one fn per Slack method
    ├── pagination.ex                # cursor draining
    ├── rate_limiter.ex              # minimal token bucket
    └── error.ex                     # typed API/HTTP errors
lib/mix/tasks/slack_go_go_go.ping.ex # mix slack_go_go_go.ping
config/config.exs                    # + client knobs (base_url, retries, rate…)
config/runtime.exs                   # (already reads the 3 secret env vars)
test/slack_go_go_go/
├── slack/{auth,client,api,pagination,message}_test.exs
└── support/fixtures/*.json          # canned Slack payloads
```

`application.ex` gains two children: `SlackGoGoGo.Slack.Auth` and
`SlackGoGoGo.Slack.RateLimiter` (replacing the `# M1:` stub).

---

## 3. Tasks

### 3.1 Error type — `SlackGoGoGo.Slack.Error`

- Exception struct with `:code`, `:message`, `:retryable?`, `:source`
  (`:slack` | `:http` | `:network`).
- `SlackGoGoGo.Slack.Error.exception/1` for `raise`, plus plain `new/1` for
  `{:error, %Error{}}` returns.
- Maps Slack API `error` strings (`invalid_auth`, `ratelimited`, `channel_not_found`,
  `not_in_channel`, `already_reacted`, `too_many_emoji`, …) to `:code` +
  `:retryable?`.

### 3.2 Message struct — `SlackGoGoGo.Message`

```elixir
defmodule SlackGoGoGo.Message do
  defstruct ts: nil, user: nil, text: nil, thread_ts: nil, channel: nil,
            reactions: [], raw: nil
end
```

- `reactions` are `%{name: String.t(), users: [String.t()], count: pos_integer()}`.
- `from_slack(map, opts \\ [])` normalises a Slack message payload, injecting
  `:channel` when supplied (history payloads omit it; the caller knows the channel).
- Preserve the original map in `:raw` for anything later milestones need.

### 3.3 Auth — `SlackGoGoGo.Slack.Auth` (GenServer)

State: `%Auth{mode, token, cookie, user_id, team_id, status}` where
`status ∈ :unconfigured | :ok | {:error, reason}`.

- `init/1` reads `Application.get_env(:slack_go_go_go, :slack)`:
  - both session token + cookie present → `mode: :session`;
  - elif bot token present → `mode: :bot`;
  - else → `status: :unconfigured` (app still boots; see §5).
- On configured credentials, validate eagerly with `auth.test` at startup; store
  `user_id`/`team_id`, or `{:error, reason}` on failure. **Never crash the
  supervision tree** on a Slack auth/network error — log loudly and expose status.
- Public API: `status/0`, `me/0` → `{:ok, %{user_id, team_id}} | {:error, _}`,
  `resolve_user/1` (`:me` → stored id, `"U123"` → `"U123"`),
  `headers/0` → auth headers for the current mode.

Headers by mode:

| mode | headers |
|------|---------|
| `:session` | `Authorization: Bearer xoxc-…` + `Cookie: d=xoxd-…` |
| `:bot` | `Authorization: Bearer xoxb-…` |

### 3.4 Client behaviour + Req impl

```elixir
defmodule SlackGoGoGo.Slack.Client do
  @type method :: :auth_test | :users_info | :conversations_history |
                  :conversations_replies | :reactions_add | :reactions_remove |
                  :chat_post_message
  @callback request(method(), map()) ::
              {:ok, map()} | {:error, SlackGoGoGo.Slack.Error.t()}
end
```

`SlackGoGoGo.Slack.ReqClient`:

- Base URL `https://slack.com/api/` (configurable), POST with JSON body
  (`Content-Type: application/json; charset=utf-8`), `Authorization`/`Cookie` from
  `Auth.headers/0`.
- **Slack returns HTTP 200 even for API errors** (`{"ok": false, "error": ...}`) —
  so check the JSON `ok` field, not just status. Map `ok: false` → `Error`.
- Retry wrapper: on 429/5xx/network error, up to `max_retries` with exponential
  backoff + jitter; honour `Retry-After` header when present. Use `X-Slack-No-Retry: 1`
  only for idempotent-safe calls (defer to M9 for fine-tuning).
- Call `RateLimiter.await/1` before each request.
- Unit-tested with `Req.Test` (stub responses), asserting exact method, path, headers
  (incl. the `Cookie`), and JSON body — no network.

### 3.5 API — `SlackGoGoGo.Slack.Api`

Thin functions that call `client.request/2` and decode/reshape:

| fn | Slack method | returns |
|----|--------------|---------|
| `auth_test/0` | `auth.test` | `%{user_id, team_id, team, user}` |
| `users_info/1` | `users.info` | user map |
| `history/2` | `conversations.history` | `{:ok, [Message.t()], meta}` |
| `replies/3` | `conversations.replies` | `{:ok, [Message.t()], meta}` |
| `add_reaction/3` | `reactions.add` | `:ok` |
| `remove_reaction/3` | `reactions.remove` | `:ok` |
| `post_message/3` | `chat.postMessage` | `%{ts, channel}` |

`history`/`replies` normalise payloads into `%Message{}` (channel injected) and return
pagination `meta` (`%{has_more, next_cursor}`).

### 3.6 Pagination — `SlackGoGoGo.Slack.Pagination`

```elixir
paginate(fetch, max_pages \\ 50)
# fetch: (cursor | nil) -> {:ok, items, %{has_more, next_cursor}} | {:error, _}
```

- Drains cursors while `has_more` and page budget remains; returns
  `{:ok, items, %{pages, truncated}}` (truncated when `max_pages` hit).
- `Api.history/2` and `Api.replies/3` use it internally.

### 3.7 Rate limiter — `SlackGoGoGo.Slack.RateLimiter` (GenServer)

- Minimal token bucket: `rate` (req/s) and `burst` from config. `await/1` blocks until
  a token is available (bounded wait; returns `:ok` or `{:error, :timeout}`).
- Global, single-instance (fine for a personal bot).

### 3.8 Config

`config/config.exs` — add client knobs under `config :slack_go_go_go, :slack`:

```elixir
config :slack_go_go_go, :slack,
  base_url: "https://slack.com/api/",
  timeout: 15_000,
  max_retries: 3,
  rate: 1.0,        # req/s
  burst: 3,
  max_pages: 50
```

Secrets stay in `runtime.exs` (already wired in M0).

### 3.9 Ping task — `mix slack_go_go_go.ping`

`Mix.Tasks.SlackGoGoGo.Ping`:

- Calls `Auth.status/0` and prints, human-readable and with secrets redacted:

```text
mode: session | bot | unconfigured
user:  <name>  (<user_id>)
team:  <team>  (<team_id>)
```

- On `:unconfigured` or auth failure, prints the concrete reason + the §1.1
  instructions. Exits non-zero on failure (so it's scriptable).

---

## 4. Verification / acceptance criteria

- [ ] `mix slack_go_go_go.ping` with a real session prints the authenticated user id
      and team; with no tokens it prints `unconfigured` + guidance and exits non-zero.
- [ ] `mix test` green: unit tests cover request shape (method/path/headers/`Cookie`/
      body) via `Req.Test` with fixture payloads.
- [ ] `ok: false` responses are converted to typed `Error`s (not treated as success).
- [ ] 429/5xx retry + `Retry-After` honoured (asserted via stubbed responses).
- [ ] Pagination drains cursors and stops at `max_pages` with `truncated: true`.
- [ ] `%Message{}` normaliser maps `ts`/`user`/`text`/`thread_ts`/`reactions`
      correctly from a fixture.
- [ ] App still boots with no Slack env vars (Auth starts `:unconfigured`).
- [ ] `mix format --check-formatted`, `mix credo --strict`, `mix dialyzer` green.

---

## 5. Risks & decisions

| Risk / decision | Handling |
|-----------------|----------|
| `xoxc` session token sometimes needs `https://api.slack.com/api/` rather than `slack.com/api/` | `base_url` is configurable; document the swap in the ping error message. |
| Slack returns HTTP 200 for API errors | Check `ok` field in JSON (the classic gotcha). |
| Auth failure at boot could crash the app | Auth starts `:unconfigured`/error state instead of crashing; `ping` surfaces it. |
| Rate limits (tier caps) | Minimal global token bucket now; per-method tuning deferred to M9. |
| Atom method set is fixed | Fine — Slack methods are a known, bounded set; keep `Slack.methods()` as the source of truth. |
| `DESIGN.md` / `PLAN.md` namespace drift | Reconciled — all docs now use `SlackGoGoGo`. |

## 6. Exit

M1 is **done** when every box in §4 is ticked and `mix slack_go_go_go.ping` succeeds
against the real session. M2 (rule engine) then builds on `%Message{}` with no
dependency on the transport internals.
