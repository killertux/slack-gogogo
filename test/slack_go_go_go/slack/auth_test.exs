defmodule SlackGoGoGo.Slack.AuthTest do
  use ExUnit.Case

  alias SlackGoGoGo.Slack.Auth
  alias SlackGoGoGo.Test.Fixtures

  setup do
    :persistent_term.put({Auth, :headers}, %{})
    on_exit(fn -> :persistent_term.put({Auth, :headers}, %{}) end)
    :ok
  end

  test "is :unconfigured when no credentials are present" do
    # The app boots without credential env vars, so the running Auth is unconfigured.
    assert Auth.status() == :unconfigured
    assert {:error, :unconfigured} = Auth.me()
    assert Auth.headers() == %{}
  end

  test "build_headers/3 produces session headers (Authorization + Cookie)" do
    headers = Auth.build_headers(:session, "xoxc-token", "xoxd-cookie")
    assert headers["Authorization"] == "Bearer xoxc-token"
    assert headers["Cookie"] == "d=xoxd-cookie"
  end

  test "build_headers/3 produces bot headers (Authorization only)" do
    headers = Auth.build_headers(:bot, "xoxb-token", nil)
    assert headers["Authorization"] == "Bearer xoxb-token"
    assert Map.has_key?(headers, "Cookie") == false
  end

  test "resolve_user/1 maps :me to the stored id and passes ids through" do
    assert Auth.resolve_user("U123") == "U123"
    assert Auth.resolve_user(:me) == nil
  end

  test "configured auth validates to :ok after a successful auth.test" do
    original = Application.get_env(:slack_go_go_go, :slack, [])

    Application.put_env(
      :slack_go_go_go,
      :slack,
      Keyword.put(original, :session_token, "xoxc-token")
      |> Keyword.put(:session_cookie, "xoxd-cookie")
    )

    on_exit(fn -> Application.put_env(:slack_go_go_go, :slack, original) end)

    Req.Test.stub(:req_stub, fn conn -> Req.Test.json(conn, Fixtures.load!("auth_test.json")) end)

    {:ok, state, {:continue, :validate}} = Auth.init([])
    {:noreply, state} = Auth.handle_continue(:validate, state)

    assert state.status == :ok
    assert state.user_id == "U0123456789"
    assert state.team_id == "T024681012"
    assert state.user == "alice"
    assert state.team == "Acme Corp"
  end

  test "configured auth keeps a non-crashing error status when auth.test fails" do
    original = Application.get_env(:slack_go_go_go, :slack, [])

    Application.put_env(
      :slack_go_go_go,
      :slack,
      Keyword.put(original, :session_token, "xoxc-wrong")
      |> Keyword.put(:session_cookie, "xoxd-wrong")
    )

    on_exit(fn -> Application.put_env(:slack_go_go_go, :slack, original) end)

    Req.Test.stub(:req_stub, fn conn ->
      Req.Test.json(conn, %{"ok" => false, "error" => "invalid_auth"})
    end)

    {:ok, state, {:continue, :validate}} = Auth.init([])
    {:noreply, state} = Auth.handle_continue(:validate, state)

    assert {:error, %SlackGoGoGo.Slack.Error{code: :invalid_auth}} = state.status
  end
end
