defmodule SlackGoGoGo.MessageTest do
  use ExUnit.Case

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Test.Fixtures

  test "from_slack/2 normalises fields from a fixture" do
    fixture = Fixtures.load!("message.json")
    msg = Message.from_slack(fixture, channel: "C1234567890")

    assert %Message{} = msg
    assert msg.ts == "1700000000.000100"
    assert msg.user == "U0123456789"
    assert msg.text == "Hello from the fixture"
    assert msg.thread_ts == "1699999999.000100"
    assert msg.channel == "C1234567890"

    assert msg.reactions == [
             %{name: "thumbsup", users: ["U1", "U2"], count: 2},
             %{name: "heart", users: ["U3"], count: 1}
           ]

    assert msg.raw == fixture
  end

  test "from_slack/2 defaults channel to nil and reactions to []" do
    msg = Message.from_slack(%{"ts" => "1", "user" => "U1", "text" => "hi"})
    assert msg.channel == nil
    assert msg.reactions == []
    assert msg.thread_ts == nil
  end

  test "from_slack/2 tolerates reactions with missing keys" do
    msg = Message.from_slack(%{"ts" => "1", "reactions" => [%{"name" => "wave", "count" => 3}]})
    assert msg.reactions == [%{name: "wave", users: [], count: 3}]
  end
end
