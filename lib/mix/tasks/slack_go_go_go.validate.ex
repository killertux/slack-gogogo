defmodule Mix.Tasks.SlackGoGoGo.Validate do
  @moduledoc """
  Validates every workflow `.exs` file under the workflows directory.

      mix slack_go_go_go.validate [--dir PATH]

  Does not start the application — it is a pure load through
  `SlackGoGoGo.Config.load/1`. On success it prints the number of workflows that
  loaded plus a formatted picture of them; on failure it raises, listing every error
  (so a bad file is reported even when others are fine). `--dir` defaults to the
  configured `:workflows_dir`.
  """

  use Mix.Task

  alias SlackGoGoGo.CLI
  alias SlackGoGoGo.Config

  @shortdoc "Validate all workflow .exs files"

  @impl true
  def run(args) do
    {opts, _args, _invalid} = OptionParser.parse(args, strict: [dir: :string])

    case Config.load(workflows_dir: opts[:dir]) do
      {:ok, workflows} ->
        Mix.shell().info(CLI.redact("OK: #{map_size(workflows)} workflow(s) loaded"))

        Mix.shell().info(
          CLI.redact(CLI.format_status(%{workflows: workflows, jobs: [], errors: []}))
        )

      {:error, errors} ->
        Mix.raise(CLI.redact(Config.format_errors(errors)))
    end
  end
end
