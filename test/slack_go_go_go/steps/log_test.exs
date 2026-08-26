defmodule SlackGoGoGo.Steps.LogTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Steps.Log
  alias SlackGoGoGo.Workflow.Context

  test "logs at :info by default and passes the context through unchanged" do
    ctx = Context.new(workflow: :wf)

    log =
      capture_log(fn ->
        assert {:ok, ctx} = Log.run(ctx, message: "hello")
        assert ctx.workflow == :wf
      end)

    assert log =~ "hello"
  end

  test "logs at the given level" do
    log =
      capture_log(fn ->
        assert {:ok, _ctx} = Log.run(Context.new(), message: "careful", level: :warning)
      end)

    assert log =~ "careful"
  end

  test "rejects an invalid level" do
    assert {:error, _} = NimbleOptions.validate([message: "x", level: :nope], Log.schema())
    assert {:ok, _} = NimbleOptions.validate([message: "x"], Log.schema())
  end
end
