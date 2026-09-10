defmodule SlackGoGoGo.Steps.TransformMessagesTest do
  use ExUnit.Case, async: true

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Steps.TransformMessages
  alias SlackGoGoGo.Workflow.Context

  describe "regex operation" do
    test "extracts the first capture group when present" do
      ctx = Context.new(messages: [
        msg("1.0", "Deploy: my-app v1.2.3"),
        msg("2.0", "Deploy: other-service")
      ])

      assert {:ok, ctx} = TransformMessages.run(ctx, text: [regex: ~r/Deploy: (.+)/])
      assert Enum.map(ctx.messages, & &1.text) == ["my-app v1.2.3", "other-service"]
    end

    test "falls back to the full match when there are no capture groups" do
      ctx = Context.new(messages: [msg("1.0", "deploy my-app")])

      assert {:ok, ctx} = TransformMessages.run(ctx, text: [regex: ~r/deploy .+/])
      assert hd(ctx.messages).text == "deploy my-app"
    end

    test "sets text to nil when the regex does not match" do
      ctx = Context.new(messages: [
        msg("1.0", "some random text"),
        msg("2.0", "Deploy: my-app")
      ])

      assert {:ok, ctx} = TransformMessages.run(ctx, text: [regex: ~r/Deploy: (.+)/])
      assert Enum.map(ctx.messages, & &1.text) == [nil, "my-app"]
    end

    test "handles nil and empty text gracefully" do
      ctx = Context.new(messages: [
        %Message{ts: "1.0", user: "U1", text: nil, channel: "C1"},
        %Message{ts: "2.0", user: "U1", text: "", channel: "C1"},
        msg("3.0", "Deploy: app")
      ])

      assert {:ok, ctx} = TransformMessages.run(ctx, text: [regex: ~r/Deploy: (.+)/])
      assert Enum.map(ctx.messages, & &1.text) == [nil, nil, "app"]
    end

    test "ignores unknown operations and leaves text untouched" do
      ctx = Context.new(messages: [msg("1.0", "hello")])

      assert {:ok, ctx} = TransformMessages.run(ctx, text: [unknown: "op"])
      assert hd(ctx.messages).text == "hello"
    end
  end

  describe "schema" do
    test "validates with a text keyword list" do
      schema = TransformMessages.schema()
      assert {:ok, _} = NimbleOptions.validate([text: [regex: ~r/test/]], schema)
    end

    test "validates without any options" do
      schema = TransformMessages.schema()
      assert {:ok, _} = NimbleOptions.validate([], schema)
    end
  end

  defp msg(ts, text) do
    %Message{ts: ts, user: "U1", text: text, channel: "C1"}
  end
end
