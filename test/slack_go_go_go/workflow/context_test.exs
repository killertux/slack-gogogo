defmodule SlackGoGoGo.Workflow.ContextTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Workflow.Context

  describe "new/1" do
    test "defaults to an empty run" do
      assert %Context{
               workflow: nil,
               messages: [],
               vars: %{},
               results: %{},
               state: %{},
               run_id: nil,
               dry_run: false
             } = Context.new()
    end

    test "accepts field overrides" do
      ctx = Context.new(run_id: "r1", dry_run: true, messages: [:a])
      assert ctx.run_id == "r1"
      assert ctx.dry_run == true
      assert ctx.messages == [:a]
    end
  end

  describe "put_messages/2" do
    test "replaces the message set" do
      ctx = Context.new(messages: [:old])
      assert Context.put_messages(ctx, [:new]).messages == [:new]
    end
  end

  describe "put_result/3 and put_results/2" do
    test "put_result/3 stores a single named result" do
      ctx = Context.put_result(Context.new(), :count, 3)
      assert ctx.results == %{count: 3}
    end

    test "put_results/2 merges a map of results" do
      ctx = Context.new(results: %{count: 1})
      ctx = Context.put_results(ctx, %{count: 2, extra: "x"})
      assert ctx.results == %{count: 2, extra: "x"}
    end
  end

  describe "put_state/3" do
    test "stores a key in the scratch state" do
      ctx = Context.put_state(Context.new(), :thread_roots, %{"t1" => :root})
      assert ctx.state == %{thread_roots: %{"t1" => :root}}
    end
  end
end
