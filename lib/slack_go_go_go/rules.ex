defmodule SlackGoGoGo.Rules do
  @moduledoc """
  The public facade for the rule engine.

  `import SlackGoGoGo.Rules` gives the M5 DSL and tests a single entrypoint to the
  predicate builders, combinators, `eval/3`, and the parsing helpers.
  """

  alias SlackGoGoGo.Rules.Combinators
  alias SlackGoGoGo.Rules.Predicate
  alias SlackGoGoGo.Rules.Rule

  defdelegate eval(rule, message, env), to: Rule
  defdelegate has_reaction(name), to: Predicate
  defdelegate missing_reaction(name), to: Predicate
  defdelegate text_matches(re), to: Predicate
  defdelegate thread_root_matches(re), to: Predicate
  defdelegate author_is(user), to: Predicate
  defdelegate is_thread_root(bool), to: Predicate
  defdelegate newer_than(duration), to: Predicate
  defdelegate older_than(duration), to: Predicate
  defdelegate in_channel(channel), to: Predicate
  defdelegate all_of(rules), to: Combinators
  defdelegate any_of(rules), to: Combinators
  defdelegate none_of(rules), to: Combinators
  defdelegate parse_duration(duration), to: Predicate
  defdelegate parse_ts(ts), to: Predicate

  @doc """
  The default `env` map for `eval/3`.

  `:now` defaults to the current UTC time; the other keys are empty placeholders until
  M3's filter step populates them from `Auth` and batched thread fetches.
  """
  def default_env do
    %{me: nil, now: DateTime.utc_now(), thread_roots: %{}, channels: %{}}
  end
end
