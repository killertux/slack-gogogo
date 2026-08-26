defmodule SlackGoGoGo.ConfigTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Config
  alias SlackGoGoGo.Config.Error
  alias SlackGoGoGo.Workflow.Workflow

  @valid_dir Path.expand("support/fixtures/workflows", __DIR__)
  @invalid_dir Path.expand("support/fixtures/workflows_invalid", __DIR__)

  describe "load/1" do
    test "returns a map of normalised workflows for the two valid fixtures" do
      assert {:ok, map} = Config.load(workflows_dir: @valid_dir)

      assert Enum.sort(Map.keys(map)) == ["react-and-forward", "tag-missing-done"]

      # Options are normalised through Workflow.validate/1: `on_error: :halt` default.
      wf = map["react-and-forward"]
      assert %Workflow{name: "react-and-forward", schedule: "*/15 * * * *"} = wf

      assert Enum.map(wf.steps, & &1.name) ==
               [:fetch_my_recent, :only_eyed, :tag_them, :summarize]

      Enum.each(wf.steps, fn spec -> assert spec.options[:on_error] == :halt end)
    end

    test "reports an unknown step type with a file and the validation reason" do
      {:error, errors} = Config.load(workflows_dir: @invalid_dir)

      err =
        find_reason(errors, fn {:validation, reasons} ->
          Enum.any?(reasons, &match?({:step, 0, :unknown_type, :totally_unknown}, &1))
        end)

      assert %Error{
               file: file,
               reason: {:validation, [{:step, 0, :unknown_type, :totally_unknown}]}
             } = err

      assert String.ends_with?(file, "invalid_unknown_type.exs")
      assert Config.format_errors(errors) =~ "unknown step type :totally_unknown"
    end

    test "reports a missing required option" do
      {:error, errors} = Config.load(workflows_dir: @invalid_dir)

      err =
        find_reason(errors, fn {:validation, reasons} ->
          Enum.any?(reasons, &match?({:step, 0, :invalid_options, _}, &1))
        end)

      assert %Error{file: file, reason: {:validation, [{:step, 0, :invalid_options, msg}]}} = err
      assert String.ends_with?(file, "invalid_options.exs")
      assert msg =~ "channel"
      assert Config.format_errors(errors) =~ "invalid options:"
    end

    test "rejects a file that evaluates to a non-workflow" do
      {:error, errors} = Config.load(workflows_dir: @invalid_dir)

      err = find_reason(errors, &match?({:expected_workflow, _}, &1))

      assert %Error{file: file, reason: {:expected_workflow, [:not, :a, :workflow]}} = err
      assert String.ends_with?(file, "not_a_workflow.exs")
      assert Config.format_errors(errors) =~ "expected the file to evaluate to a %Workflow{}"
    end

    test "a raising file yields an eval error carrying file and line" do
      {:error, errors} = Config.load(workflows_dir: @invalid_dir)

      err = find_reason(errors, &match?({:eval, _}, &1))

      assert %Error{file: file, line: line, reason: {:eval, "boom at load time"}} = err
      assert String.ends_with?(file, "raises.exs")
      assert is_integer(line)
      assert Config.format_errors(errors) =~ "raises.exs:"
    end

    test "a syntax error carries the file and line from the exception itself" do
      tmp = tmp_dir()

      on_exit(fn -> File.rm_rf!(tmp) end)

      File.write!(Path.join(tmp, "bad.exs"), "this is not valid elixir (((\n")

      assert {:error, [%Error{file: file, line: line, reason: {:eval, message}}]} =
               Config.load(workflows_dir: tmp)

      assert String.ends_with?(file, "bad.exs")
      assert line == 1
      assert message =~ "token missing"

      assert Config.format_errors([%Error{file: file, line: line, reason: {:eval, message}}]) =~
               "bad.exs:1:"
    end

    test "detects duplicate workflow names across files" do
      tmp = tmp_dir()

      on_exit(fn -> File.rm_rf!(tmp) end)

      body =
        "import SlackGoGoGo.DSL\n" <>
          "workflow \"same-name\" do\n" <>
          "  step :a, :filter, where: has_reaction(\"eyes\")\nend\n"

      File.write!(Path.join(tmp, "a.exs"), body)
      File.write!(Path.join(tmp, "b.exs"), body)

      assert {:error, errors} = Config.load(workflows_dir: tmp)

      dups = Enum.filter(errors, &match?(%Error{reason: {:duplicate_name, "same-name"}}, &1))
      assert length(dups) == 2
      assert Config.format_errors(errors) =~ "duplicate workflow name \"same-name\""
    end
  end

  describe "load!/1" do
    test "returns the map on success" do
      map = Config.load!(workflows_dir: @valid_dir)
      assert Map.has_key?(map, "react-and-forward")
    end

    test "raises ArgumentError listing every load error at once" do
      error =
        assert_raise ArgumentError, fn ->
          Config.load!(workflows_dir: @invalid_dir)
        end

      assert error.message =~ "invalid_unknown_type.exs"
      assert error.message =~ "raises.exs:"
      assert error.message =~ "boom at load time"
    end
  end

  defp find_reason(errors, matcher) do
    Enum.find(errors, fn %Error{reason: reason} -> matcher.(reason) end)
  end

  defp tmp_dir do
    path = Path.join(System.tmp_dir!(), "slack_go_go_go_#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    path
  end
end
