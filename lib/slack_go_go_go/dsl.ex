defmodule SlackGoGoGo.DSL do
  @moduledoc """
  The `.exs` workflow DSL: turns a `workflow ... do ... end` block into a
  `%SlackGoGoGo.Workflow.Workflow{}`.

  A `.exs` workflow file ends with a `workflow/2` block that evaluates to the struct.
  `step/3` and `filter/2` are plain functions (their arguments are already evaluated
  — e.g. `has_reaction("eyes")` is a `%Rule{}`, `channel: src` is a resolved binding),
  so only `workflow/2` is a macro. Importing this module also brings in the rule
  builders, so `import SlackGoGoGo.DSL` is the single entrypoint a workflow file
  needs.

  Each `workflow/2` block records its name/options and accumulated steps in a
  single-frame region of the calling process's dictionary. The macro wraps the block
  in `try/after`, so a raising block cannot leak the frame into the loader's process.
  """

  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Workflow.Workflow

  # -- rule builders (re-exported so `import SlackGoGoGo.DSL` is enough) --------

  defdelegate has_reaction(name), to: Rules
  defdelegate missing_reaction(name), to: Rules
  defdelegate text_matches(re), to: Rules
  defdelegate thread_root_matches(re), to: Rules
  defdelegate author_is(user), to: Rules
  defdelegate is_thread_root(bool), to: Rules
  defdelegate newer_than(duration), to: Rules
  defdelegate older_than(duration), to: Rules
  defdelegate in_channel(channel), to: Rules
  defdelegate all_of(rules), to: Rules
  defdelegate any_of(rules), to: Rules
  defdelegate none_of(rules), to: Rules

  @frame_key {__MODULE__, :frame}

  @doc """
  Declares a workflow: a `name` (and optional `schedule:`/`vars:`/`enabled:`), a
  list of `step/3`/`filter/2` calls in order, and it evaluates to the built
  `%Workflow{}`.

  ## Examples

      workflow "react-and-forward", schedule: "*/15 * * * *" do
        step :fetch, :slack_fetch_messages, channel: "C1", limit: 20
        filter :only_eyed, has_reaction("eyes")
      end
  """
  defmacro workflow(name, opts \\ [], do: block) do
    mod = __MODULE__

    quote do
      unquote(mod).begin_workflow(unquote(name), unquote(opts))

      try do
        unquote(block)
        unquote(mod).end_workflow()
      after
        unquote(mod).cleanup()
      end
    end
  end

  @doc """
  Registers a step into the current workflow block.

  `type` is one of `SlackGoGoGo.Workflow.Step.types/0` (e.g. `:slack_fetch_messages`),
  and `opts` is a keyword list validated against that step's schema at load time.
  """
  def step(name, type, opts \\ []) do
    {n, o, steps} = Process.get(@frame_key, {nil, [], []})
    Process.put(@frame_key, {n, o, [Workflow.step(name, type, opts) | steps]})
    :ok
  end

  @doc "Shorthand for `step(name, :filter, where: rule)`."
  def filter(name, rule), do: step(name, :filter, where: rule)

  @doc false
  def begin_workflow(name, opts) do
    Process.put(@frame_key, {name, opts, []})
    :ok
  end

  @doc false
  def end_workflow do
    {name, opts, steps} = Process.get(@frame_key, {nil, [], []})
    Process.delete(@frame_key)

    opts =
      opts
      |> Keyword.put(:name, name)
      |> Keyword.update(:vars, %{}, &normalize_vars/1)
      |> Keyword.put(:steps, Enum.reverse(steps))

    Workflow.new(opts)
  end

  @doc false
  def cleanup do
    Process.delete(@frame_key)
    :ok
  end

  defp normalize_vars(vars) when is_map(vars), do: vars
  defp normalize_vars(vars) when is_list(vars), do: Map.new(vars)
end
