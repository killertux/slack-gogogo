defmodule SlackGoGoGo.DSLTest do
  use ExUnit.Case, async: true

  import SlackGoGoGo.DSL

  alias SlackGoGoGo.Rules.Rule
  alias SlackGoGoGo.Workflow.StepSpec
  alias SlackGoGoGo.Workflow.Workflow

  describe "workflow/2" do
    test "evaluates to a %Workflow{} with name, schedule, and ordered steps" do
      src = "C0123456789"
      dst = "C9876543210"

      wf =
        workflow "react-and-forward", schedule: "*/15 * * * *" do
          step(:fetch_my_recent, :slack_fetch_messages, channel: src, user: :me, limit: 20)

          filter(:only_eyed, has_reaction("eyes"))

          step(:tag_them, :slack_add_reaction, channel: src, reaction: "white_check_mark")

          step(:summarize, :slack_post_message,
            channel: dst,
            text: "Tagged {{ count }} messages with :white_check_mark:"
          )
        end

      assert %Workflow{name: "react-and-forward", schedule: "*/15 * * * *", enabled: true} = wf

      assert Enum.map(wf.steps, fn %StepSpec{name: name} -> name end) ==
               [:fetch_my_recent, :only_eyed, :tag_them, :summarize]

      # The `filter/2` sugar becomes a `:filter` step carrying the `%Rule{}`.
      assert [_, %StepSpec{type: :filter, options: %{where: %Rule{}}}, _, _] = wf.steps
      assert Enum.at(wf.steps, 1).options[:where] == has_reaction("eyes")
    end

    test "builds a combinator rule via all_of and a regex thread_root_matches" do
      wf =
        workflow "tag-missing-done", schedule: "0 * * * *" do
          step(:fetch_all, :slack_fetch_messages,
            channel: "C0123456789",
            limit: 200,
            resolve_thread_roots: true
          )

          filter(
            :needs_done,
            all_of([thread_root_matches(~r/migration/i), missing_reaction("done")])
          )
        end

      filter_spec = Enum.at(wf.steps, 1)

      assert %Rule{
               kind: :all,
               rules: [
                 %Rule{kind: :predicate, predicate: :thread_root_matches, args: ~r/migration/i},
                 %Rule{kind: :predicate, predicate: :missing_reaction, args: "done"}
               ]
             } = filter_spec.options[:where]
    end

    test "leaves no stale frame when the block raises" do
      assert_raise RuntimeError, ~r/boom/, fn ->
        workflow "boom", schedule: "0 0 * * *" do
          step(:a, :slack_fetch_messages, channel: "C1")
          raise "boom"
        end
      end

      assert Process.get({SlackGoGoGo.DSL, :frame}) == nil
    end

    test "normalises a keyword-list vars into a map" do
      wf =
        workflow "t", vars: [me: "U1", channels: %{a: 1}] do
          step(:a, :filter, where: has_reaction("eyes"))
        end

      assert wf.vars == %{me: "U1", channels: %{a: 1}}
    end

    test "a map vars is left untouched" do
      wf =
        workflow "t", vars: %{me: "U1"} do
          step(:a, :filter, where: has_reaction("eyes"))
        end

      assert wf.vars == %{me: "U1"}
    end

    test "passes `enabled: false` and `schedule` through to the struct" do
      wf =
        workflow "t", schedule: "0 9 * * *", enabled: false do
          step(:a, :filter, where: has_reaction("eyes"))
        end

      assert wf.enabled == false
      assert wf.schedule == "0 9 * * *"
    end
  end
end
