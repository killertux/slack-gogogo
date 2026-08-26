defmodule SlackGoGoGo.CLI do
  @moduledoc """
  Helpers shared by the `mix slack_go_go_go.*` tasks.

  The formatting functions (`format_table/2`, `format_report/1`, `format_status/1`)
  are pure and unit-testable in isolation. `ensure_started/0` is the one exception:
  it loads `config/runtime.exs` and starts the application for the tasks that need
  the Slack session. Tasks forward every rendered string through `redact/1` so Slack
  tokens never reach the terminal.
  """

  alias SlackGoGoGo.Workflow.Runner.Report

  @redact_regex ~r/xox[a-z]-[A-Za-z0-9._-]+/

  @doc """
  Aligns `headers` and `rows` into fixed-width, space-padded columns.

  Column widths are computed from the widest cell in each column (headers included)
  and columns are joined with two spaces. Returns a single string (no trailing
  newline); callers pass it to `Mix.shell().info/1`.
  """
  @spec format_table([String.t()], [[String.t()]]) :: String.t()
  def format_table(headers, rows) do
    widths = column_widths([headers | rows])

    Enum.map_join([headers | rows], "\n", &render_row(&1, widths))
  end

  @doc """
  Renders a `%Runner.Report{}` as a human-readable block (rendered by `run/1`).

  Prints workflow, status, run id, duration, a per-step table, and the result map.
  """
  @spec format_report(Report.t()) :: String.t()
  def format_report(%Report{} = report) do
    header = [
      "workflow: #{report.workflow}",
      "status:   #{report.status}",
      "run_id:   #{report.run_id}",
      "duration: #{report.duration_ms}ms"
    ]

    steps =
      case report.steps do
        [] ->
          []

        steps ->
          table =
            format_table(
              ["name", "type", "status", "duration_ms", "error"],
              Enum.map(steps, &step_row/1)
            )
            |> indent(2)

          ["steps:", table]
      end

    error =
      case report.error do
        nil -> []
        {step, reason} -> ["error:    #{step}: #{inspect(reason)}"]
      end

    results = ["results: #{format_results(report.results)}"]

    (header ++ steps ++ error ++ results) |> Enum.join("\n")
  end

  @doc """
  Renders `Scheduler.status/0` (or an equivalent map) as a table plus a job list.

  Accepts `%{workflows: map, jobs: [workflow_name], errors: [Config.Error.t()]}`.
  """
  @spec format_status(%{workflows: map(), jobs: [String.t()], errors: [term()]}) :: String.t()
  def format_status(%{workflows: workflows, jobs: jobs, errors: errors}) do
    rows =
      workflows
      |> Enum.sort_by(fn {name, _wf} -> name end)
      |> Enum.map(fn {name, wf} ->
        [name, schedule_str(wf.schedule), to_string(wf.enabled)]
      end)

    table = format_table(["NAME", "SCHEDULE", "ENABLED"], rows)
    job_line = "scheduled jobs: #{Enum.join(jobs, ", ")}"

    lines =
      [table, job_line] ++
        case errors do
          [] -> []
          _errors -> [format_errors(errors)]
        end

    Enum.join(lines, "\n")
  end

  @doc """
  Scrubs Slack session/bot tokens and cookie values from any output.

  Matches `xoxc-`, `xoxd-`, `xoxb-`, and `xoxp-` token strings (the `d=<xoxd-…>`
  cookie value included), so no secret ever reaches the terminal.
  """
  @spec redact(String.t()) :: String.t()
  def redact(string) when is_binary(string) do
    Regex.replace(@redact_regex, string, "[redacted]")
  end

  @doc """
  Loads `config/runtime.exs` and starts the application.

  Custom Mix tasks do **not** load `config/runtime.exs` (only `mix run` and
  `mix test` do), so secrets from `.env`/the environment would otherwise never be
  read. Running the `app.config` task first mirrors what `mix run` does; it is a
  no-op when the config has already been loaded (e.g. under `mix test`).
  """
  @spec ensure_started() :: {:ok, [atom()]} | {:error, term()}
  def ensure_started do
    Mix.Task.run("app.config")
    Application.ensure_all_started(:slack_go_go_go)
  end

  # -- table rendering -----------------------------------------------------------

  defp column_widths(rows) do
    widths = rows |> List.first() |> Enum.map(&String.length(to_string(&1)))

    Enum.reduce(rows, widths, fn row, acc -> update_widths(row, acc) end)
  end

  defp update_widths(row, widths) do
    row
    |> Enum.with_index()
    |> Enum.reduce(widths, fn {cell, index}, acc ->
      width = String.length(to_string(cell))
      current = Enum.at(acc, index, 0)
      List.replace_at(acc, index, max(current, width))
    end)
  end

  defp render_row(row, widths) do
    row
    |> Enum.with_index()
    |> Enum.map_join("  ", fn {cell, index} ->
      String.pad_trailing(to_string(cell), Enum.at(widths, index, String.length(to_string(cell))))
    end)
    |> String.trim_trailing()
  end

  # -- report rendering ----------------------------------------------------------

  defp step_row(step) do
    [
      to_string(step.name),
      inspect(step.type),
      to_string(step.status),
      to_string(step.duration_ms),
      error_cell(step.error)
    ]
  end

  defp error_cell(nil), do: ""
  defp error_cell(error), do: inspect(error)

  defp format_results(results) when map_size(results) == 0, do: "{}"

  defp format_results(results) do
    results
    |> Enum.sort_by(fn {key, _value} -> to_string(key) end)
    |> Enum.map_join(", ", fn {key, value} -> "#{key}=#{render_result_value(value)}" end)
  end

  defp render_result_value(value) when is_binary(value), do: value
  defp render_result_value(value) when is_boolean(value), do: to_string(value)
  defp render_result_value(value) when is_nil(value), do: "nil"
  defp render_result_value(value) when is_number(value), do: to_string(value)
  defp render_result_value(value) when is_atom(value), do: to_string(value)
  defp render_result_value(value), do: inspect(value)

  # -- status rendering ----------------------------------------------------------

  defp schedule_str(nil), do: "none"
  defp schedule_str(schedule) when is_binary(schedule), do: schedule
  defp schedule_str(schedule), do: to_string(schedule)

  # Prefixes every line of a multi-line string with `n` spaces (for sub-sections).
  defp indent(string, n) do
    pad = String.duplicate(" ", n)

    string
    |> String.split("\n")
    |> Enum.map_join("\n", &(pad <> &1))
  end

  defp format_errors(errors) do
    "errors:\n" <>
      Enum.map_join(errors, "\n", fn error ->
        location =
          cond do
            is_binary(error.file) and is_integer(error.line) -> "#{error.file}:#{error.line}"
            is_binary(error.file) -> error.file
            true -> "unknown"
          end

        "#{location}: #{inspect(error.reason)}"
      end)
  end
end
