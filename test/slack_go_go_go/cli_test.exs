defmodule SlackGoGoGo.CLITest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.CLI
  alias SlackGoGoGo.Workflow.Runner.Report
  alias SlackGoGoGo.Workflow.Runner.StepReport
  alias SlackGoGoGo.Workflow.Workflow

  describe "format_table/2" do
    test "aligns headers and rows into fixed-width columns joined by two spaces" do
      table = CLI.format_table(["name", "size"], [["apple", "3"], ["pear", "42"]])

      assert table == "name   size\napple  3\npear   42"
    end

    test "pads to the widest cell per column" do
      table = CLI.format_table(["NAME", "SCHEDULE"], [["react-and-forward", "*/15 * * * *"]])

      [header, row] = String.split(table, "\n")

      assert String.starts_with?(header, "NAME")
      assert header =~ "SCHEDULE"
      assert String.starts_with?(row, "react-and-forward")
      assert row =~ "*/15 * * * *"
    end

    test "with no rows renders just the header line" do
      assert CLI.format_table(["A", "B"], []) == "A  B"
    end
  end

  describe "format_report/1" do
    test "renders workflow, status, run id, duration, step table, and results" do
      report = report(ok: true)

      output = CLI.format_report(report)

      assert output =~ "workflow: cli-demo"
      assert output =~ "status:   ok"
      assert output =~ "run_id:   abc1234"
      assert output =~ "duration: 37ms"
      assert output =~ "steps:"
      assert output =~ "fetch"
      assert output =~ ":slack_fetch_messages"
      assert output =~ "post"
      assert output =~ "results: count=1, reactions_added=0"
    end

    test "renders the failing step and its error when the run failed" do
      report = %{
        report(ok: true)
        | status: :error,
          error: {:fetch, :boom}
      }

      output = CLI.format_report(report)

      assert output =~ "status:   error"
      assert output =~ "error:    fetch: :boom"
    end
  end

  describe "format_status/1" do
    test "renders a NAME / SCHEDULE / ENABLED table plus the scheduled jobs line" do
      workflows = %{
        "react-and-forward" =>
          Workflow.new(name: "react-and-forward", schedule: "*/15 * * * *", enabled: true),
        "tag" => Workflow.new(name: "tag", enabled: true)
      }

      output = CLI.format_status(%{workflows: workflows, jobs: ["react-and-forward"], errors: []})

      assert output =~ "NAME"
      assert output =~ "SCHEDULE"
      assert output =~ "ENABLED"
      assert output =~ "react-and-forward"
      assert output =~ "*/15 * * * *"
      assert output =~ "tag"
      # the schedule-less workflow renders "none"
      assert output =~ "none"
      assert output =~ "scheduled jobs: react-and-forward"
    end

    test "appends an errors block when load errors are present" do
      output =
        CLI.format_status(%{
          workflows: %{},
          jobs: [],
          errors: [
            %SlackGoGoGo.Config.Error{file: "workflows/bad.exs:3", reason: {:eval, "boom"}}
          ]
        })

      assert output =~ "errors:"
      assert output =~ "workflows/bad.exs:3"
      assert output =~ ":eval"
    end
  end

  describe "redact/1" do
    test "scrubs session, cookie, bot, and app token prefixes" do
      input = "xoxc-11111 xoxd-22222 xoxb-33333 xoxp-44444"
      assert CLI.redact(input) == "[redacted] [redacted] [redacted] [redacted]"
    end

    test "scrubs the d=<xoxd-…> cookie value" do
      assert CLI.redact("d=xoxd-abcDEF.ghi.1-2") == "d=[redacted]"
    end

    test "scrubs a token embedded in surrounding text" do
      assert CLI.redact("token xoxb-abcDEF.ghi_jkl-mno here") == "token [redacted] here"
    end

    test "leaves non-secret text intact" do
      assert CLI.redact("just some plain text") == "just some plain text"
    end
  end

  defp report(opts) do
    %Report{
      workflow: "cli-demo",
      run_id: "abc1234",
      status: Keyword.get(opts, :status, :ok),
      duration_ms: 37,
      steps: [
        %StepReport{
          name: :fetch,
          type: :slack_fetch_messages,
          status: :ok,
          duration_ms: 12
        },
        %StepReport{name: :post, type: :slack_post_message, status: :ok, duration_ms: 0}
      ],
      results: %{count: 1, reactions_added: 0}
    }
  end
end
