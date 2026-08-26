defmodule SlackGoGoGo.Steps.FilterTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Steps.Filter
  alias SlackGoGoGo.Workflow.Context

  @root %Message{ts: "1.0", user: "U1", text: "Root text", thread_ts: "1.0", channel: "C1"}
  @reply %Message{ts: "2.0", user: "U2", text: "A reply", thread_ts: "1.0", channel: "C1"}

  test "keeps messages matching a predicate and updates count" do
    ctx = Context.new(messages: [@root, @reply])
    assert {:ok, ctx} = Filter.run(ctx, where: Rules.author_is("U1"))
    assert Enum.map(ctx.messages, & &1.user) == ["U1"]
    assert ctx.results[:count] == 1
  end

  test "matches thread root text via state.thread_roots" do
    ctx =
      Context.new(
        messages: [@reply],
        state: %{thread_roots: %{"1.0" => @root}}
      )

    assert {:ok, ctx} = Filter.run(ctx, where: Rules.thread_root_matches(~r/root text/i))
    assert length(ctx.messages) == 1
    assert ctx.results[:count] == 1
  end

  test "narrows to an empty set when nothing matches" do
    ctx = Context.new(messages: [@root, @reply])
    assert {:ok, ctx} = Filter.run(ctx, where: Rules.text_matches(~r/nomatch/))
    assert ctx.messages == []
    assert ctx.results[:count] == 0
  end

  test "schemas require a where rule" do
    schema = Filter.schema()
    assert {:error, _} = NimbleOptions.validate([], schema)
    assert {:error, _} = NimbleOptions.validate([where: %{}], schema)
    assert {:ok, _} = NimbleOptions.validate([where: Rules.has_reaction("eyes")], schema)
  end
end
