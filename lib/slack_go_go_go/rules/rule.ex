defmodule SlackGoGoGo.Rules.Rule do
  @moduledoc """
  The rule AST and its evaluator.

  A `%Rule{}` is either a single *leaf predicate* or a combinator over sub-rules. It
  is pure data: evaluate it against a `%SlackGoGoGo.Message{}` and an `env` map (see
  `SlackGoGoGo.Rules.default_env/0`). No Slack I/O and no processes are involved.
  """

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules.Predicate

  defstruct kind: :predicate,
            predicate: nil,
            args: nil,
            rules: []

  @type kind :: :predicate | :all | :any | :none

  @type t :: %__MODULE__{
          kind: kind(),
          predicate: atom() | nil,
          args: term(),
          rules: [t()]
        }

  @doc "Builds a leaf predicate rule."
  @spec predicate(atom(), term()) :: t()
  def predicate(name, arg), do: %__MODULE__{kind: :predicate, predicate: name, args: arg}

  @doc "Builds an `all_of` combinator rule."
  @spec all([t()]) :: t()
  def all(rules), do: %__MODULE__{kind: :all, rules: rules}

  @doc "Builds an `any_of` combinator rule."
  @spec any([t()]) :: t()
  def any(rules), do: %__MODULE__{kind: :any, rules: rules}

  @doc "Builds an `none_of` combinator rule."
  @spec none([t()]) :: t()
  def none(rules), do: %__MODULE__{kind: :none, rules: rules}

  @doc """
  Evaluates a rule against a message and env, returning a boolean.

  Empty-list identities hold: `all([])` is `true`, `any([])` is `false`, and
  `none([])` is `true`.
  """
  @spec eval(t(), Message.t(), map()) :: boolean()
  def eval(%__MODULE__{kind: :predicate} = rule, msg, env) do
    Predicate.evaluate(rule.predicate, msg, rule.args, env)
  end

  def eval(%__MODULE__{kind: :all, rules: rules}, msg, env) do
    Enum.all?(rules, &eval(&1, msg, env))
  end

  def eval(%__MODULE__{kind: :any, rules: rules}, msg, env) do
    Enum.any?(rules, &eval(&1, msg, env))
  end

  def eval(%__MODULE__{kind: :none, rules: rules}, msg, env) do
    not Enum.any?(rules, &eval(&1, msg, env))
  end
end
