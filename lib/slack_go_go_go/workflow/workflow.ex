defmodule SlackGoGoGo.Workflow.StepSpec do
  @moduledoc """
  A single configured step inside a `%SlackGoGoGo.Workflow.Workflow{}`.

  `name` is the step's unique label (used in the run report and error tuples),
  `type` is a registered step type atom (see `SlackGoGoGo.Workflow.Step.types/0`),
  and `options` holds the validated option map for that step type. Options are
  stored as a map (not a keyword list) and come out of `Workflow.validate!/1` with
  their schema defaults (e.g. `on_error: :halt`) already filled in.
  """

  defstruct name: nil, type: nil, options: %{}

  @type t :: %__MODULE__{
          name: atom(),
          type: atom(),
          options: map()
        }
end

defmodule SlackGoGoGo.Workflow.Workflow do
  @moduledoc """
  A validated workflow: an ordered list of steps plus the metadata the runner needs.

  A `%Workflow{}` is plain data built with `step/3` and `new/1`, then validated with
  `validate!/1` (or `validate/1`), which resolves every step type, checks names are
  unique atoms, validates each step's options against its schema, and fills in
  option defaults. The M5 DSL config loader will produce these structs; the M4
  `SlackGoGoGo.Workflow.Runner` executes them.

  `schedule` is stored now for M6's scheduler but is unused by the runner.
  """

  alias SlackGoGoGo.Workflow.Step
  alias SlackGoGoGo.Workflow.StepSpec

  defstruct name: nil,
            schedule: nil,
            steps: [],
            vars: %{},
            enabled: true

  @type t :: %__MODULE__{
          name: String.t() | nil,
          schedule: String.t() | nil,
          steps: [StepSpec.t()],
          vars: map(),
          enabled: boolean()
        }

  @doc """
  Builds a step entry.

  ## Examples

      Workflow.step(:fetch, :slack_fetch_messages, channel: "C1")
      Workflow.step(:filter, :filter, where: Rules.has_reaction("eyes"))
  """
  @spec step(atom(), atom(), keyword() | map()) :: StepSpec.t()
  def step(name, type, options \\ %{}),
    do: %StepSpec{name: name, type: type, options: Map.new(options)}

  @doc "Builds a `%Workflow{}` from a map or keyword list."
  @spec new(keyword() | map()) :: t()
  def new(attrs), do: struct!(__MODULE__, attrs)

  @doc """
  Validates a workflow, returning `{:ok, normalized}` or `{:error, reasons}`.

  Reasons are accumulated across all checks so callers can surface every problem at
  once. On success the returned workflow is *normalised*: every step's options are
  run through `NimbleOptions.validate!` against its schema, so defaults like
  `on_error: :halt` are filled in before the runner sees them.
  """
  @spec validate(t()) :: {:ok, t()} | {:error, [term()]}
  def validate(%__MODULE__{} = workflow) do
    errors =
      validate_name(workflow.name) ++
        validate_steps(workflow.steps)

    case errors do
      [] -> {:ok, normalize(workflow)}
      errors -> {:error, errors}
    end
  end

  @doc """
  Like `validate/1` but raises `ArgumentError` on failure, listing every reason.
  """
  @spec validate!(t()) :: t()
  def validate!(%__MODULE__{} = workflow) do
    case validate(workflow) do
      {:ok, normalized} ->
        normalized

      {:error, reasons} ->
        raise ArgumentError, format_reasons(reasons)
    end
  end

  # -- validation ------------------------------------------------------------

  defp validate_name(name) when is_binary(name) and byte_size(name) > 0, do: []
  defp validate_name(_name), do: [{:name, :required}]

  defp validate_steps([]), do: [{:steps, :empty}]
  defp validate_steps(steps) when not is_list(steps), do: [{:steps, :invalid}]

  defp validate_steps(steps) do
    steps
    |> Enum.with_index()
    |> Enum.flat_map(fn {spec, index} -> validate_step(spec, index, steps) end)
  end

  defp validate_step(%StepSpec{} = spec, index, steps) do
    type_errors = validate_type(spec, index)

    name_errors =
      cond do
        not is_atom(spec.name) ->
          [{:step, index, :invalid_name, spec.name}]

        duplicate_name?(spec, steps) ->
          [{:step, index, :duplicate_name, spec.name}]

        true ->
          []
      end

    options_errors =
      case type_errors do
        [] -> validate_options(spec, index)
        _ -> []
      end

    type_errors ++ name_errors ++ options_errors
  end

  defp validate_step(_other, index, _steps), do: [{:step, index, :invalid_spec, :none}]

  defp validate_type(%StepSpec{} = spec, index) do
    case try_resolve(spec.type) do
      {:ok, _module} -> []
      :error -> [{:step, index, :unknown_type, spec.type}]
    end
  end

  defp duplicate_name?(%StepSpec{name: name}, steps) when is_atom(name) do
    steps
    |> Enum.filter(&match?(%StepSpec{}, &1))
    |> Enum.count(&match?(%StepSpec{name: ^name}, &1)) > 1
  end

  defp duplicate_name?(_spec, _steps), do: false

  defp validate_options(%StepSpec{} = spec, index) do
    schema = Step.resolve!(spec.type).schema()

    case NimbleOptions.validate(Map.to_list(spec.options), schema) do
      {:ok, _validated} ->
        []

      {:error, %NimbleOptions.ValidationError{message: message}} ->
        [{:step, index, :invalid_options, message}]
    end
  end

  # -- normalisation ---------------------------------------------------------

  defp normalize(%__MODULE__{} = workflow) do
    steps =
      Enum.map(workflow.steps, fn %StepSpec{} = spec ->
        schema = Step.resolve!(spec.type).schema()
        validated = NimbleOptions.validate!(Map.to_list(spec.options), schema)
        %StepSpec{spec | options: Map.new(validated)}
      end)

    %{workflow | steps: steps}
  end

  defp try_resolve(type) do
    {:ok, Step.resolve!(type)}
  rescue
    KeyError -> :error
  end

  defp format_reasons(reasons) do
    details = Enum.map_join(reasons, "\n  - ", &format_reason/1)
    "workflow validation failed:\n  - #{details}"
  end

  defp format_reason({:name, :required}), do: "name must be a non-empty binary"
  defp format_reason({:steps, :empty}), do: "steps must be a non-empty list"
  defp format_reason({:steps, :invalid}), do: "steps must be a list of StepSpec entries"

  defp format_reason({:step, index, reason, value}) do
    "step #{index}: #{format_step_reason(reason, value)}"
  end

  defp format_step_reason(:unknown_type, type), do: "unknown step type #{inspect(type)}"
  defp format_step_reason(:duplicate_name, name), do: "duplicate step name #{inspect(name)}"
  defp format_step_reason(:invalid_name, name), do: "invalid step name #{inspect(name)}"
  defp format_step_reason(:invalid_spec, _), do: "entry is not a %StepSpec{}"

  defp format_step_reason(:invalid_options, message) do
    "invalid options: #{message}"
  end
end
