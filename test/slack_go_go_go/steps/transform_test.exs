defmodule SlackGoGoGo.Steps.TransformTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Steps.Transform
  alias SlackGoGoGo.Workflow.Context

  @messages [
    %Message{ts: "1.0", user: "U1", text: "a", channel: "C1"},
    %Message{ts: "2.0", user: "U2", text: "b", channel: "C1"}
  ]

  test ":messages_count stores the message-set size" do
    ctx = Context.new(messages: @messages)
    assert {:ok, ctx} = Transform.run(ctx, values: [count: :messages_count])
    assert ctx.results[:count] == 2
  end

  test ":messages stores the message list itself" do
    ctx = Context.new(messages: @messages)
    assert {:ok, ctx} = Transform.run(ctx, values: [messages: :messages])
    assert ctx.results[:messages] == @messages
  end

  test "literals are stored as-is and multiple values are reduced in order" do
    ctx = Context.new(messages: @messages)

    assert {:ok, ctx} =
             Transform.run(ctx, values: [count: :messages_count, channel: "C1", flag: true])

    assert ctx.results == %{count: 2, channel: "C1", flag: true}
  end

  test "schemas require a values keyword list" do
    schema = Transform.schema()
    assert {:error, _} = NimbleOptions.validate([], schema)
    assert {:error, _} = NimbleOptions.validate([values: %{count: :messages_count}], schema)
    assert {:ok, _} = NimbleOptions.validate([values: [count: :messages_count]], schema)
  end
end
