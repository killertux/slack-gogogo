defmodule SlackGoGoGo.Rules.Combinators do
  @moduledoc """
  The `all_of` / `any_of` / `none_of` combinators.

  They are named this way because `and`/`or`/`not` are reserved in Elixir. `none_of/1`
  is the negation primitive, and the empty-list identities (`all_of([]) == true`,
  `any_of([]) == false`, `none_of([]) == true`) are treated as definitions.
  """

  alias SlackGoGoGo.Rules.Rule

  @doc "All sub-rules must match."
  @spec all_of([Rule.t()]) :: Rule.t()
  def all_of(rules), do: Rule.all(rules)

  @doc "At least one sub-rule must match."
  @spec any_of([Rule.t()]) :: Rule.t()
  def any_of(rules), do: Rule.any(rules)

  @doc "No sub-rule may match."
  @spec none_of([Rule.t()]) :: Rule.t()
  def none_of(rules), do: Rule.none(rules)
end
