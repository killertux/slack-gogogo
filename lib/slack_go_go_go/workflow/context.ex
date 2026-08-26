defmodule SlackGoGoGo.Workflow.Context do
  @moduledoc """
  The state that flows between steps in a workflow run.

  A `%Context{}` carries the message set under evaluation, the template/var
  overrides (`vars`), the named step outputs (`results`), arbitrary cross-step
  scratch (`state`), and run-level metadata. Steps are pure functions that take a
  `%Context{}` and return a new one (or `{:error, term}`); nothing here is
  mutable or process-backed.

  Convention: `results[:count]` always reflects the current message-set size, so
  the M4 template `{{ count }}` works out of the box — sources and the `:filter`
  step both maintain it.
  """

  alias SlackGoGoGo.Workflow.Context

  @type t :: %__MODULE__{
          workflow: term(),
          messages: [SlackGoGoGo.Message.t()],
          vars: map(),
          results: map(),
          state: map(),
          run_id: String.t() | nil,
          dry_run: boolean()
        }

  defstruct workflow: nil,
            messages: [],
            vars: %{},
            results: %{},
            state: %{},
            run_id: nil,
            dry_run: false

  @doc "Builds a new `%Context{}` from the given fields."
  @spec new(keyword() | map()) :: t()
  def new(opts \\ []) do
    struct!(__MODULE__, opts)
  end

  @doc "Replaces the message set."
  @spec put_messages(t(), [SlackGoGoGo.Message.t()]) :: t()
  def put_messages(%Context{} = ctx, messages), do: %{ctx | messages: messages}

  @doc "Stores a single named step result (e.g. `:count`)."
  @spec put_result(t(), atom(), term()) :: t()
  def put_result(%Context{} = ctx, name, value),
    do: %{ctx | results: Map.put(ctx.results, name, value)}

  @doc "Merges a map of named results into the context."
  @spec put_results(t(), map()) :: t()
  def put_results(%Context{} = ctx, results),
    do: %{ctx | results: Map.merge(ctx.results, results)}

  @doc "Stores a key in the cross-step scratch `state` map."
  @spec put_state(t(), atom(), term()) :: t()
  def put_state(%Context{} = ctx, key, value), do: %{ctx | state: Map.put(ctx.state, key, value)}
end
