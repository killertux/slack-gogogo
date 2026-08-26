defmodule SlackGoGoGo.Steps.Slack.FetchMessages do
  @moduledoc """
  `:slack_fetch_messages` — fetches channel history as a source step.

  Pulls `conversations.history` via `SlackGoGoGo.Slack.Api.history/2`, optionally
  filters by author, sets `results[:count]`, and—when `resolve_thread_roots: true`—
  batches `conversations.replies` for every reply's `thread_ts` so the filter step
  can match against root text. A failed root fetch is logged and skipped
  (best-effort), but an unfetchable history **halts** the workflow.

  By default the fetch is bounded to the last 12 hours (`oldest = now − 12h`;
  `latest` stays unset so Slack defaults it to now), so a channel with a long
  history never returns a huge backlog. Override with `within: "1h"` / `within:
  "7d"`, or set `oldest`/`latest` explicitly. `since: :last_run` still takes
  precedence over the window.

  ## Delta fetching

  With `since: :last_run` the step reads the workflow's stored high-water `ts`
  cursor (from `SlackGoGoGo.Workflow.State`, or from `ctx.state[:high_water_ts]`
  when present — the hermetic test seam) and passes it to Slack as `oldest`, so a
  scheduled delta workflow only fetches messages newer than the last processed one.
  After a successful fetch the cursor is advanced to the newest fetched `ts`, again
  via `State`/`ctx.state`. `oldest`/`latest` may also be set explicitly.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  @default_window "12h"

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Slack.Api
  alias SlackGoGoGo.Slack.Auth
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.State
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++
      [
        channel: [type: :string, required: true],
        user: [type: {:or, [{:in, [:me]}, :string]}],
        limit: [type: :non_neg_integer],
        max_pages: [type: :non_neg_integer],
        resolve_thread_roots: [type: :boolean, default: false],
        since: [type: {:in, [:last_run]}],
        within: [type: :string],
        oldest: [type: :string],
        latest: [type: :string]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    channel = opts[:channel]
    oldest = resolve_since(opts[:since], ctx) || opts[:oldest] || window_oldest(ctx, opts)

    with {:ok, raw_messages, _meta} <- Api.history(channel, fetch_opts(opts, oldest)) do
      messages = filter_user(raw_messages, opts[:user])
      ctx = ctx |> Context.put_messages(messages) |> Context.put_result(:count, length(messages))

      ctx =
        if opts[:resolve_thread_roots],
          do: resolve_thread_roots(ctx, messages, channel),
          else: ctx

      # Advance the cursor on the *raw* fetched set, not the user-filtered one, so a
      # delta run never re-fetches (and re-filters) the same window just because the
      # newest message did not match the author filter.
      ctx = maybe_advance_cursor(ctx, opts[:since], raw_messages)
      {:ok, ctx}
    end
  end

  defp fetch_opts(opts, oldest) do
    []
    |> maybe_put(:limit, opts[:limit])
    |> maybe_put(:max_pages, opts[:max_pages])
    |> maybe_put(:oldest, oldest)
    |> maybe_put(:latest, opts[:latest])
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  # Resolve the `oldest` bound for a `since: :last_run` fetch. `ctx.state[:high_water_ts]`
  # is the test seam (short-circuits the State GenServer); otherwise read the live cursor.
  defp resolve_since(:last_run, %Context{} = ctx) do
    case Map.fetch(ctx.state, :high_water_ts) do
      {:ok, ts} ->
        ts

      :error ->
        case ctx.workflow && ctx.workflow.name do
          name when is_binary(name) -> State.high_water_ts(name)
          _ -> nil
        end
    end
  end

  defp resolve_since(_since, _ctx), do: nil

  # The default `oldest` bound: `now - within` (default 12h). `now` comes from
  # `ctx.vars[:now]` when injected (hermetic tests), else the wall clock.
  defp window_oldest(ctx, opts) do
    window = opts[:within] || @default_window
    to_string(DateTime.to_unix(now(ctx)) - Rules.parse_duration(window))
  end

  defp now(ctx), do: Map.get(ctx.vars, :now) || DateTime.utc_now()

  defp maybe_advance_cursor(%Context{} = ctx, :last_run, messages) do
    name = ctx.workflow && ctx.workflow.name

    case {name, max_ts(messages)} do
      # Advance only when we know the workflow name (never pollute the shared State
      # store with a `nil` key) and there is actually a newer message.
      {name, ts} when is_binary(name) and not is_nil(ts) ->
        State.put_high_water(name, ts)
        State.put_last_run_at(name, DateTime.utc_now())
        Context.put_state(ctx, :high_water_ts, ts)

      _ ->
        ctx
    end
  end

  defp maybe_advance_cursor(%Context{} = ctx, _since, _messages), do: ctx

  # Newest message `ts` (numeric, so it orders correctly regardless of digit width).
  defp max_ts([]), do: nil
  defp max_ts(messages), do: Enum.max_by(messages, &ts_value(&1.ts)).ts

  defp ts_value(ts) do
    case Float.parse(ts) do
      {value, _rest} -> value
      :error -> 0.0
    end
  end

  defp filter_user(messages, nil), do: messages
  defp filter_user(messages, :me), do: filter_user(messages, safe_resolve(:me))
  defp filter_user(messages, user), do: Enum.filter(messages, &(&1.user == user))

  # Resolve `:me` to the stored id, never letting a down/briefly-restarting Auth
  # GenServer escape as an uncontrolled `:noproc` exit (a source that cannot resolve
  # its filter degrades to a no-op filter instead of crashing the step).
  defp safe_resolve(:me) do
    Auth.resolve_user(:me)
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end

  defp resolve_thread_roots(%Context{} = ctx, messages, channel) do
    roots =
      messages
      |> Enum.filter(&(&1.thread_ts != nil and &1.thread_ts != &1.ts))
      |> Enum.map(& &1.thread_ts)
      |> Enum.uniq()

    existing = Map.get(ctx.state, :thread_roots, %{})

    thread_roots =
      Enum.reduce(roots, existing, fn ts, acc ->
        case Api.replies(channel, ts, max_pages: 1) do
          {:ok, [%Message{} = root | _], _meta} ->
            Map.put(acc, ts, root)

          {:ok, [], _meta} ->
            acc

          {:error, reason} ->
            require Logger
            Logger.warning("could not fetch thread root #{ts}: #{inspect(reason)}")
            acc
        end
      end)

    Context.put_state(ctx, :thread_roots, thread_roots)
  end
end
