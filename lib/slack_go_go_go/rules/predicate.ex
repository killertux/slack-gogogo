defmodule SlackGoGoGo.Rules.Predicate do
  @moduledoc """
  The nine leaf predicates and their evaluators.

  Builders return a `%SlackGoGoGo.Rules.Rule{}`; the private `*?/3` functions implement
  matching against a `%SlackGoGoGo.Message{}` and an `env` map. Predicates are pure —
  they never call Slack or spawn processes; any data they need (the authenticated user,
  `now`, thread roots, channel names) comes from `env`.

  Reaction names are bare (`"eyes"`, no `:` wrapping) — that is how Slack returns them.
  """

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules.Rule

  # ---- builders (re-exported by the DSL in M5) ----

  @doc "Matches when the message carries a reaction with the given bare `name`."
  def has_reaction(name), do: Rule.predicate(:has_reaction, name)

  @doc "Matches when the message does *not* carry the given reaction."
  def missing_reaction(name), do: Rule.predicate(:missing_reaction, name)

  @doc "Matches when `msg.text` matches the regex."
  def text_matches(re), do: Rule.predicate(:text_matches, re)

  @doc "Matches when the *thread root's* text matches the regex (see env.thread_roots)."
  def thread_root_matches(re), do: Rule.predicate(:thread_root_matches, re)

  @doc "Matches when the message author is `:me` (env.me) or a given user id."
  def author_is(user), do: Rule.predicate(:author_is, user)

  @doc "Matches when the message is (or is not) a thread root."
  # Name is fixed by the public DSL surface (DESIGN §6/§7) — it's a builder, not a predicate fn.
  # credo:disable-for-next-line Credo.Check.Readability.PredicateFunctionNames
  def is_thread_root(bool), do: Rule.predicate(:is_thread_root, bool)

  @doc "Matches when the message is newer than the given duration (e.g. `\"24h\"`)."
  def newer_than(duration), do: Rule.predicate(:newer_than, duration)

  @doc "Matches when the message is older than the given duration (e.g. `\"30m\"`)."
  def older_than(duration), do: Rule.predicate(:older_than, duration)

  @doc "Matches when the message channel equals the resolved channel (name → id via env)."
  def in_channel(channel), do: Rule.predicate(:in_channel, channel)

  # ---- evaluators ----

  defp has_reaction?(msg, name, _env) do
    Enum.any?(msg.reactions || [], &(&1.name == name))
  end

  defp missing_reaction?(msg, name, env), do: not has_reaction?(msg, name, env)

  defp text_matches?(msg, %Regex{} = re, _env) do
    Regex.match?(re, msg.text || "")
  end

  # A non-Regex arg is a config error; degrade to false rather than raising mid-eval.
  defp text_matches?(_msg, _re, _env), do: false

  defp thread_root_matches?(msg, %Regex{} = re, env) do
    root_ts = msg.thread_ts || msg.ts
    roots = Map.get(env, :thread_roots, %{})

    root = if root_ts == msg.ts, do: msg, else: roots[root_ts]

    root != nil and Regex.match?(re, root.text || "")
  end

  defp thread_root_matches?(_msg, _re, _env), do: false

  defp author_is?(msg, :me, env) do
    case Map.get(env, :me) do
      me when is_binary(me) -> msg.user == me
      _ -> false
    end
  end

  defp author_is?(msg, user, _env), do: msg.user == user

  defp thread_root?(msg, expected, _env) when is_boolean(expected) do
    root?(msg) == expected
  end

  defp thread_root?(_msg, _expected, _env), do: false

  defp newer_than?(msg, duration, env) when is_binary(duration) do
    with %DateTime{} = now <- Map.get(env, :now),
         {:ok, ts} <- parse_ts(msg.ts) do
      ts > ts_to_unix(now) - parse_duration(duration)
    else
      _ -> false
    end
  end

  defp newer_than?(_msg, _duration, _env), do: false

  defp older_than?(msg, duration, env) when is_binary(duration) do
    with %DateTime{} = now <- Map.get(env, :now),
         {:ok, ts} <- parse_ts(msg.ts) do
      ts < ts_to_unix(now) - parse_duration(duration)
    else
      _ -> false
    end
  end

  defp older_than?(_msg, _duration, _env), do: false

  defp in_channel?(msg, "#" <> _ = channel, env) do
    channels = Map.get(env, :channels, %{})

    case channels[channel] do
      nil -> false
      id -> msg.channel == id
    end
  end

  defp in_channel?(msg, id, _env), do: msg.channel == id

  defp root?(%Message{thread_ts: nil}), do: true
  defp root?(%Message{thread_ts: ts, ts: ts}), do: true
  defp root?(_), do: false

  # One builder + one `*?/3` evaluator + one entry here per predicate.
  defp evaluators do
    %{
      has_reaction: &has_reaction?/3,
      missing_reaction: &missing_reaction?/3,
      text_matches: &text_matches?/3,
      thread_root_matches: &thread_root_matches?/3,
      author_is: &author_is?/3,
      is_thread_root: &thread_root?/3,
      newer_than: &newer_than?/3,
      older_than: &older_than?/3,
      in_channel: &in_channel?/3
    }
  end

  @doc """
  Dispatches a predicate by name to its evaluator.

  Raises on an unknown name — config is validated at load, so this surfaces bad
  predicate names early (M5).
  """
  @spec evaluate(atom(), Message.t(), term(), map()) :: boolean()
  def evaluate(name, msg, arg, env) do
    case Map.fetch(evaluators(), name) do
      {:ok, fun} -> fun.(msg, arg, env)
      :error -> raise ArgumentError, "unknown predicate: #{inspect(name)}"
    end
  end

  # ---- helpers (public, for testing & loading) ----

  @doc """
  Parses a duration string (`"90s"`, `"30m"`, `"2h"`, `"7d"`) into integer seconds.

  Raises `ArgumentError` on bad input — config is trusted and validated at load (M5).
  """
  @spec parse_duration(String.t()) :: non_neg_integer()
  def parse_duration(duration) when is_binary(duration) do
    case Regex.run(~r/^(\d+)([smhd])$/, String.trim(duration), capture: :all_but_first) do
      [value, unit] ->
        value |> String.to_integer() |> unit_to_seconds(unit)

      nil ->
        raise ArgumentError, "invalid duration: #{inspect(duration)}"
    end
  end

  @doc """
  Parses a Slack `ts` (`"1700000000.000100"`) into float epoch seconds.

  Returns `{:ok, seconds}` or `:error`. Only well-formed, non-negative integer
  timestamps (optionally with a `.` fraction) are accepted — leading signs, junk
  suffixes, and extra dots are rejected so a malformed ts can't silently skew time
  predicates. Time predicates return `false` on `:error`.
  """
  @spec parse_ts(String.t() | nil) :: {:ok, float()} | :error
  def parse_ts(ts) when is_binary(ts) do
    case Regex.run(~r/^(\d+)(?:\.(\d+))?$/, String.trim(ts)) do
      [_, whole | _] -> {:ok, String.to_integer(whole) * 1.0}
      nil -> :error
    end
  end

  def parse_ts(_other), do: :error

  @doc "Converts a `DateTime` to integer Unix seconds."
  @spec ts_to_unix(DateTime.t()) :: integer()
  def ts_to_unix(%DateTime{} = dt), do: DateTime.to_unix(dt)

  defp unit_to_seconds(value, "s"), do: value
  defp unit_to_seconds(value, "m"), do: value * 60
  defp unit_to_seconds(value, "h"), do: value * 3600
  defp unit_to_seconds(value, "d"), do: value * 86_400
end
