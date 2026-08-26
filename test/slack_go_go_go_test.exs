defmodule SlackGoGoGoTest do
  use ExUnit.Case

  test "application boots" do
    assert {:ok, _apps} = Application.ensure_all_started(:slack_go_go_go)
    assert is_pid(Process.whereis(SlackGoGoGo.Supervisor))
  end
end
