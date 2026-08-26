defmodule SlackGoGoGo.Workflow.WorkflowTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Workflow.StepSpec
  alias SlackGoGoGo.Workflow.Workflow

  @rule Rules.has_reaction("eyes")

  describe "step/3" do
    test "builds a StepSpec with a map of options" do
      assert %StepSpec{name: :fetch, type: :slack_fetch_messages, options: %{channel: "C1"}} =
               Workflow.step(:fetch, :slack_fetch_messages, channel: "C1")
    end

    test "options default to an empty map" do
      assert %StepSpec{name: :a, type: :filter, options: %{}} = Workflow.step(:a, :filter)
    end
  end

  describe "new/1" do
    test "builds a workflow from a keyword list with sensible defaults" do
      wf = Workflow.new(name: "My workflow", schedule: "0 9 * * *", vars: %{me: "U1"})

      assert %Workflow{
               name: "My workflow",
               schedule: "0 9 * * *",
               vars: %{me: "U1"},
               enabled: true,
               steps: []
             } = wf
    end
  end

  describe "validate/1" do
    test "accepts a valid workflow and fills in option defaults" do
      wf =
        Workflow.new(
          name: "react",
          steps: [
            Workflow.step(:fetch, :slack_fetch_messages, channel: "C1"),
            Workflow.step(:filter, :filter, where: @rule)
          ]
        )

      assert {:ok, normalized} = Workflow.validate(wf)
      assert normalized.name == "react"

      # `on_error` (a common option with a :halt default) is filled in everywhere.
      Enum.each(normalized.steps, fn spec ->
        assert spec.options[:on_error] == :halt
      end)

      [fetch_spec, filter_spec] = normalized.steps
      assert fetch_spec.options[:channel] == "C1"
      assert filter_spec.options[:where] == @rule
    end

    test "rejects a missing name" do
      wf = Workflow.new(steps: [Workflow.step(:a, :filter, where: @rule)])
      assert {:error, reasons} = Workflow.validate(wf)
      assert {:name, :required} in reasons
    end

    test "rejects an empty name" do
      wf = Workflow.new(name: "", steps: [Workflow.step(:a, :filter, where: @rule)])
      assert {:error, reasons} = Workflow.validate(wf)
      assert {:name, :required} in reasons
    end

    test "rejects empty steps" do
      assert {:error, reasons} = Workflow.new(name: "x") |> Workflow.validate()
      assert {:steps, :empty} in reasons
    end

    test "rejects an unknown step type" do
      wf = Workflow.new(name: "x", steps: [Workflow.step(:a, :nope, [])])
      assert {:error, reasons} = Workflow.validate(wf)
      assert {:step, 0, :unknown_type, :nope} in reasons
    end

    test "rejects a duplicate step name" do
      wf =
        Workflow.new(
          name: "x",
          steps: [
            Workflow.step(:a, :filter, where: @rule),
            Workflow.step(:a, :transform, values: [count: :messages_count])
          ]
        )

      assert {:error, reasons} = Workflow.validate(wf)
      assert {:step, 0, :duplicate_name, :a} in reasons
      assert {:step, 1, :duplicate_name, :a} in reasons
    end

    test "rejects a non-atom step name" do
      wf = Workflow.new(name: "x", steps: [Workflow.step("a", :filter, where: @rule)])
      assert {:error, reasons} = Workflow.validate(wf)
      assert {:step, 0, :invalid_name, "a"} in reasons
    end

    test "rejects a non-StepSpec entry without raising" do
      mixed = Workflow.new(name: "x", steps: [Workflow.step(:a, :filter, where: @rule), :junk])
      assert {:error, reasons} = Workflow.validate(mixed)
      assert {:step, 1, :invalid_spec, :none} in reasons
    end

    test "rejects invalid step options" do
      wf = Workflow.new(name: "x", steps: [Workflow.step(:a, :filter, where: 123)])
      assert {:error, reasons} = Workflow.validate(wf)
      assert [{:step, 0, :invalid_options, _message}] = reasons
    end

    test "accumulates multiple reasons" do
      wf = Workflow.new(name: "", steps: [Workflow.step(:a, :nope, [])])
      assert {:error, reasons} = Workflow.validate(wf)
      assert {:name, :required} in reasons
      assert {:step, 0, :unknown_type, :nope} in reasons
    end
  end

  describe "validate!/1" do
    test "returns the normalised workflow on success" do
      wf =
        Workflow.new(
          name: "x",
          steps: [Workflow.step(:fetch, :slack_fetch_messages, channel: "C1")]
        )

      normalized = Workflow.validate!(wf)
      assert hd(normalized.steps).options[:on_error] == :halt
    end

    test "raises ArgumentError on an invalid workflow" do
      wf = Workflow.new(name: "x", steps: [Workflow.step(:a, :nope, [])])
      assert_raise ArgumentError, ~r/unknown step type/, fn -> Workflow.validate!(wf) end
    end
  end
end
