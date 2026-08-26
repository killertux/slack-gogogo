defmodule SlackGoGoGo.Workflow.TemplateTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Template

  @rule Rules.has_reaction("eyes")

  describe "resolve/2" do
    test "{{ count }} reads results[:count], then vars[:count]" do
      assert Template.resolve("{{ count }}", Context.new(results: %{count: 5})) == "5"
      assert Template.resolve("{{ count }}", Context.new(vars: %{count: 3})) == "3"
    end

    test "{{ count }} resolves to an empty string when absent" do
      assert Template.resolve("{{ count }}", Context.new()) == ""
    end

    test "supports dotted results paths" do
      assert Template.resolve("{{ results.count }}", Context.new(results: %{count: 7})) == "7"
    end

    test "supports dotted vars paths" do
      assert Template.resolve("{{ vars.me }}", Context.new(vars: %{me: "U1"})) == "U1"
    end

    test "a missing dotted path resolves to an empty string" do
      assert Template.resolve("{{ vars.nope }}", Context.new(vars: %{me: "U1"})) == ""
    end

    test "supports multiple placeholders in one string" do
      ctx = Context.new(results: %{count: 2}, vars: %{me: "U1"})
      assert Template.resolve("a {{ count }} b {{ vars.me }}", ctx) == "a 2 b U1"
    end

    test "trims whitespace inside the braces" do
      assert Template.resolve("x {{  count  }} y", Context.new(results: %{count: 9})) == "x 9 y"
    end

    test "a string with no placeholders is returned unchanged" do
      assert Template.resolve("plain", Context.new()) == "plain"
    end

    test "stringifies an integer via to_string" do
      assert Template.resolve("{{ count }}", Context.new(results: %{count: 42})) == "42"
    end

    test "renders a present zero without collapsing it" do
      assert Template.resolve("{{ count }}", Context.new(results: %{count: 0})) == "0"
    end

    test "renders a present false value distinctly from a missing key" do
      assert Template.resolve("{{ results.flag }}", Context.new(results: %{flag: false})) ==
               "false"
    end

    test "a present nil value renders as blank" do
      assert Template.resolve("{{ results.x }}", Context.new(results: %{x: nil})) == ""
    end

    test "a path into a struct resolves to blank" do
      msg = SlackGoGoGo.Message.from_slack(%{"ts" => "1.0", "user" => "U1", "text" => "hi"})
      assert Template.resolve("{{ vars.message.text }}", Context.new(vars: %{message: msg})) == ""
    end

    test "falls back to inspect for a value without String.Chars" do
      ctx = Context.new(vars: %{messages: [%{a: 1}]})
      assert Template.resolve("{{ vars.messages }}", ctx) == "[%{a: 1}]"
    end

    test "renders a list of strings without raising" do
      assert Template.resolve("{{ vars.messages }}", Context.new(vars: %{messages: ["a", "b"]})) ==
               "ab"
    end

    test "renders a list of Message structs via inspect (never raises)" do
      msg = SlackGoGoGo.Message.from_slack(%{"ts" => "1.0", "user" => "U1", "text" => "hi"})
      ctx = Context.new(vars: %{messages: [msg]})
      assert Template.resolve("{{ vars.messages }}", ctx) == inspect([msg])
    end
  end

  describe "resolve_options/2" do
    test "resolves string leaves in a map" do
      ctx = Context.new(results: %{count: 5})
      assert Template.resolve_options(%{channel: "C{{ count }}"}, ctx) == %{channel: "C5"}
    end

    test "recurses into nested maps" do
      ctx = Context.new(results: %{count: 5})

      assert Template.resolve_options(%{opts: %{text: "hi {{ count }}"}}, ctx) ==
               %{opts: %{text: "hi 5"}}
    end

    test "resolves keyword list values" do
      ctx = Context.new(results: %{count: 5})
      assert Template.resolve_options([text: "t{{ count }}"], ctx) == [text: "t5"]
    end

    test "resolves plain list elements" do
      ctx = Context.new(results: %{count: 5})
      assert Template.resolve_options(["{{ count }}", "x", 2], ctx) == ["5", "x", 2]
    end

    test "leaves structs untouched" do
      re = ~r/eyes/i

      result = Template.resolve_options(%{where: @rule, re: re}, Context.new())
      assert result.where == @rule
      assert result.re == re
    end

    test "leaves lists containing structs untouched" do
      re = ~r/eyes/i
      ctx = Context.new(results: %{count: 5})

      result = Template.resolve_options([@rule, re, "{{ count }}"], ctx)

      assert result == [@rule, re, "5"]
    end

    test "leaves non-string scalars untouched" do
      assert Template.resolve_options(%{n: 3, ok: true}, Context.new()) == %{n: 3, ok: true}
    end
  end
end
