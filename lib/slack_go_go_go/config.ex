defmodule SlackGoGoGo.Config.Error do
  @moduledoc """
  A single file-aware load failure.

  `file` is the path of the offending workflow script (nil when the failure is not
  attributable to a file, e.g. a duplicate name), `line` is set only for eval-time
  errors, and `reason` is a structured term describing the failure — one of
  `{:validation, reasons}` (from `Workflow.validate/1`), `{:expected_workflow, value}`,
  `{:eval, message}`, or `{:duplicate_name, name}`.
  """

  defstruct file: nil, line: nil, reason: nil

  @type t :: %__MODULE__{
          file: String.t() | nil,
          line: pos_integer() | nil,
          reason: term()
        }
end

defmodule SlackGoGoGo.Config do
  @moduledoc """
  Loads `.exs` workflow scripts into validated `%Workflow{}` structs.

  `load/1` globs `workflows/*.exs` under the configured `:workflows_dir`, evaluates
  each with `Code.eval_file`, validates it through `SlackGoGoGo.Workflow.validate/1`,
  and returns `{:ok, %{name => workflow}}` when every file is fine, else
  `{:error, [%Error{}]}` with one error per problem (so a CLI can list them all).
  `load!/1` raises `ArgumentError` with a formatted, file-aware message on failure.

  This module is a plain loader — no supervisor child, no `application.ex` change.
  """

  alias SlackGoGoGo.Config.Error
  alias SlackGoGoGo.Workflow.Workflow

  @spec load(keyword()) ::
          {:ok, %{String.t() => Workflow.t()}} | {:error, [Error.t()]}
  def load(opts \\ []) do
    dir =
      Keyword.get(opts, :workflows_dir) || Application.get_env(:slack_go_go_go, :workflows_dir)

    dir
    |> Path.join("*.exs")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(fn path -> {path, load_file(path)} end)
    |> collect()
  end

  @doc """
  Like `load/1` but raises `ArgumentError` listing every load error at once.
  """
  @spec load!(keyword()) :: %{String.t() => Workflow.t()}
  def load!(opts \\ []) do
    case load(opts) do
      {:ok, workflows} ->
        workflows

      {:error, errors} ->
        raise ArgumentError, format_errors(errors)
    end
  end

  @doc "Renders one line per error, prefixed with its file and (when known) line."
  @spec format_errors([Error.t()]) :: String.t()
  def format_errors(errors) do
    Enum.map_join(errors, "\n", &format_error/1)
  end

  # -- per-file evaluation -----------------------------------------------------

  defp load_file(path) do
    {value, _binding} = Code.eval_file(path)

    case value do
      %Workflow{} = wf ->
        case Workflow.validate(wf) do
          {:ok, normalized} ->
            {:ok, normalized}

          {:error, reasons} ->
            {:error, %Error{file: path, reason: {:validation, reasons}}}
        end

      other ->
        {:error, %Error{file: path, reason: {:expected_workflow, other}}}
    end
  rescue
    e ->
      {file, line} = exception_location(e, __STACKTRACE__, path)
      {:error, %Error{file: file, line: line, reason: {:eval, Exception.message(e)}}}
  end

  # A syntax/compile error (TokenMissingError, SyntaxError, CompileError, …) carries the
  # offending file and line on the struct; a runtime `raise` does not. Using the
  # exception's own location avoids mistaking the *caller's* `.exs` frame (or the
  # compiler's `lib/code.ex` frame) for the bad workflow file, which is why a syntax
  # error previously reported the wrong `file`/`line`. When the exception has no
  # location we fall back to the loaded file path and recover the line from the stack
  # frame whose `:file` is the file we are evaluating.
  defp exception_location(%{file: file, line: line}, _stacktrace, _fallback)
       when (is_binary(file) or is_list(file)) and is_integer(line) and file != "" do
    {to_string(file), line}
  end

  defp exception_location(_e, stacktrace, fallback) do
    {fallback, line_from_stacktrace(stacktrace, fallback)}
  end

  defp line_from_stacktrace(stacktrace, fallback) do
    stacktrace
    |> Enum.find(&matches_file?(&1, fallback))
    |> case do
      nil -> line_from_exs_frame(stacktrace)
      frame -> frame_line(frame)
    end
  end

  defp line_from_exs_frame(stacktrace) do
    case Enum.find(stacktrace, &exs_frame?/1) do
      nil -> nil
      frame -> frame_line(frame)
    end
  end

  defp matches_file?({_, _, _, loc}, path) when is_list(loc) do
    case loc[:file] do
      nil -> false
      file -> String.ends_with?(to_string(file), Path.basename(path))
    end
  end

  defp matches_file?(_, _), do: false

  defp exs_frame?({_, _, _, loc}) when is_list(loc) do
    (loc[:file] || "") |> to_string() |> String.ends_with?(".exs")
  end

  defp exs_frame?(_), do: false

  defp frame_line({_, _, _, loc}), do: loc[:line]

  # -- aggregation -------------------------------------------------------------

  defp collect(results) do
    oks = for {path, {:ok, wf}} <- results, do: {path, wf}

    errors =
      for {path, {:error, %Error{} = error}} <- results, do: %{error | file: error.file || path}

    all_errors = errors ++ duplicate_errors(oks)

    if all_errors == [] do
      {:ok, Map.new(oks, fn {_path, wf} -> {wf.name, wf} end)}
    else
      {:error, all_errors}
    end
  end

  defp duplicate_errors(oks) do
    oks
    |> Enum.group_by(fn {_path, wf} -> wf.name end)
    |> Enum.flat_map(&duplicate_errors_for_name/1)
  end

  defp duplicate_errors_for_name({_name, [_single]}), do: []

  defp duplicate_errors_for_name({_name, entries}) do
    Enum.map(entries, fn {path, wf} ->
      %Error{file: path, reason: {:duplicate_name, wf.name}}
    end)
  end

  # -- formatting --------------------------------------------------------------

  defp format_error(%Error{file: file, line: line, reason: reason}) do
    location =
      cond do
        is_binary(file) and is_integer(line) -> "#{file}:#{line}"
        is_binary(file) -> file
        true -> nil
      end

    prefix = if location, do: "#{location}: ", else: ""
    "#{prefix}#{format_reason(reason)}"
  end

  defp format_reason({:validation, reasons}) do
    details = Enum.map_join(reasons, "\n  - ", &format_validation_reason/1)
    "workflow validation failed:\n  - #{details}"
  end

  defp format_reason({:expected_workflow, other}) do
    "expected the file to evaluate to a %Workflow{}, got: #{inspect(other)}"
  end

  defp format_reason({:eval, message}), do: "evaluation failed: #{message}"
  defp format_reason({:duplicate_name, name}), do: "duplicate workflow name #{inspect(name)}"
  defp format_reason(other), do: inspect(other)

  defp format_validation_reason({:name, :required}), do: "name must be a non-empty binary"
  defp format_validation_reason({:steps, :empty}), do: "steps must be a non-empty list"

  defp format_validation_reason({:steps, :invalid}),
    do: "steps must be a list of StepSpec entries"

  defp format_validation_reason({:step, index, reason, value}) do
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
