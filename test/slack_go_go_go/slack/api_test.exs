defmodule SlackGoGoGo.Slack.ApiTest do
  use ExUnit.Case

  alias SlackGoGoGo.Slack.Api
  alias SlackGoGoGo.Test.Fixtures

  defmodule StubClient do
    @behaviour SlackGoGoGo.Slack.Client

    @impl true
    def request(method, params) do
      send(self(), {:requested, method, params})

      case method do
        :auth_test ->
          {:ok, %{"user_id" => "U1", "team_id" => "T1", "team" => "ACME", "user" => "alice"}}

        :users_info ->
          {:ok, %{"user" => %{"id" => "U1", "name" => "alice", "real_name" => "Alice"}}}

        :conversations_history ->
          {:ok, Fixtures.load!("history_page.json") |> Map.put("has_more", false)}

        :conversations_replies ->
          {:ok, Fixtures.load!("history_page.json") |> Map.put("has_more", false)}

        :reactions_add ->
          {:ok, %{"ok" => true}}

        :reactions_remove ->
          {:ok, %{"ok" => true}}

        :chat_post_message ->
          {:ok, %{"ok" => true, "ts" => "1700000000.000100", "channel" => "C1"}}
      end
    end
  end

  setup do
    original = Application.get_env(:slack_go_go_go, :slack, [])
    Application.put_env(:slack_go_go_go, :slack, Keyword.put(original, :client, StubClient))
    on_exit(fn -> Application.put_env(:slack_go_go_go, :slack, original) end)
    :ok
  end

  test "auth_test/0 reshapes the auth.test payload" do
    assert {:ok, %{user_id: "U1", team_id: "T1", team: "ACME", user: "alice"}} = Api.auth_test()
    assert_received {:requested, :auth_test, %{}}
  end

  test "history/2 drains a page and injects the channel" do
    assert {:ok, [msg], %{pages: 1, truncated: false}} = Api.history("C1")
    assert msg.ts == "1700000000.000100"
    assert msg.channel == "C1"
    assert_received {:requested, :conversations_history, %{"channel" => "C1"}}
  end

  test "history/2 passes oldest/latest through as time bounds" do
    assert {:ok, [msg], %{pages: 1, truncated: false}} =
             Api.history("C1", oldest: "100.0", latest: "200.0")

    assert msg.channel == "C1"

    assert_received {:requested, :conversations_history,
                     %{"channel" => "C1", "oldest" => "100.0", "latest" => "200.0"}}
  end

  test "history/2 omits oldest/latest when they are nil" do
    Api.history("C1", oldest: nil, latest: nil)
    assert_received {:requested, :conversations_history, %{"channel" => "C1"}}
  end

  test "replies/2 drains a page and injects the channel" do
    assert {:ok, [msg], %{pages: 1, truncated: false}} = Api.replies("C1", "1700000000.000100")
    assert msg.channel == "C1"

    assert_received {:requested, :conversations_replies,
                     %{"channel" => "C1", "ts" => "1700000000.000100"}}
  end

  test "users_info/1 returns the user map" do
    assert {:ok, %{"id" => "U1", "name" => "alice"}} = Api.users_info(:me)
    assert_received {:requested, :users_info, %{"user" => nil}}
  end

  test "add_reaction/3 returns :ok" do
    assert :ok = Api.add_reaction("thumbsup", "C1", "1700000000.000100")

    assert_received {:requested, :reactions_add,
                     %{
                       "name" => "thumbsup",
                       "channel" => "C1",
                       "timestamp" => "1700000000.000100"
                     }}
  end

  test "remove_reaction/3 returns :ok" do
    assert :ok = Api.remove_reaction("thumbsup", "C1", "1700000000.000100")

    assert_received {:requested, :reactions_remove,
                     %{
                       "name" => "thumbsup",
                       "channel" => "C1",
                       "timestamp" => "1700000000.000100"
                     }}
  end

  test "post_message/3 posts to the channel and returns ts + channel" do
    assert {:ok, %{ts: "1700000000.000100", channel: "C1"}} = Api.post_message("C1", "hello")
    assert_received {:requested, :chat_post_message, %{"channel" => "C1", "text" => "hello"}}
  end
end
