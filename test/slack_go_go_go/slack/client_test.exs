defmodule SlackGoGoGo.Slack.ClientTest do
  use ExUnit.Case

  alias SlackGoGoGo.Slack.Auth
  alias SlackGoGoGo.Slack.Error
  alias SlackGoGoGo.Slack.ReqClient

  @session_headers %{
    "Authorization" => "Bearer xoxc-session-token",
    "Cookie" => "d=xoxd-session-cookie"
  }

  setup do
    # Give ReqClient session headers to forward, so we can assert the Cookie header.
    :persistent_term.put({Auth, :headers}, @session_headers)
    on_exit(fn -> :persistent_term.put({Auth, :headers}, %{}) end)
    :ok
  end

  test "posts the method, auth headers (incl. Cookie) and JSON body" do
    Req.Test.stub(:req_stub, fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/api/auth.test"
      assert req_header(conn, "authorization") == "Bearer xoxc-session-token"
      assert req_header(conn, "cookie") == "d=xoxd-session-cookie"
      assert req_header(conn, "content-type") == "application/json; charset=utf-8"
      assert Req.Test.raw_body(conn) |> Jason.decode!() == %{}

      Req.Test.json(conn, %{"ok" => true})
    end)

    assert {:ok, %{"ok" => true}} = ReqClient.request(:auth_test, %{})
  end

  test "maps ok:false into a typed Slack error" do
    Req.Test.stub(:req_stub, fn conn ->
      Req.Test.json(conn, %{"ok" => false, "error" => "invalid_auth"})
    end)

    assert {:error, %Error{code: :invalid_auth, source: :slack, retryable?: false} = error} =
             ReqClient.request(:auth_test, %{})

    assert error.message == "invalid_auth"
  end

  test "retries on 429 and honours Retry-After" do
    parent = self()

    Req.Test.expect(:req_stub, fn conn ->
      send(parent, :request_made)

      conn
      |> Plug.Conn.put_resp_header("retry-after", "0")
      |> Plug.Conn.put_status(429)
      |> Req.Test.json(%{"ok" => false, "error" => "ratelimited"})
    end)

    Req.Test.expect(:req_stub, fn conn ->
      send(parent, :request_made)
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert {:ok, %{"ok" => true}} = ReqClient.request(:auth_test, %{})
    assert_received :request_made
    assert_received :request_made
    refute_received :request_made
  end

  test "retries on 5xx" do
    parent = self()

    Req.Test.expect(:req_stub, fn conn ->
      send(parent, :request_made)
      conn |> Plug.Conn.put_status(500) |> Req.Test.text("boom")
    end)

    Req.Test.expect(:req_stub, fn conn ->
      send(parent, :request_made)
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert {:ok, %{"ok" => true}} = ReqClient.request(:auth_test, %{})
    assert_received :request_made
    assert_received :request_made
    refute_received :request_made
  end

  test "retries on a network transport error" do
    parent = self()

    Req.Test.expect(:req_stub, fn conn ->
      send(parent, :request_made)
      Req.Test.transport_error(conn, :timeout)
    end)

    Req.Test.expect(:req_stub, fn conn ->
      send(parent, :request_made)
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert {:ok, %{"ok" => true}} = ReqClient.request(:auth_test, %{})
    assert_received :request_made
    assert_received :request_made
    refute_received :request_made
  end

  test "returns a typed http error for an unexpected 4xx" do
    Req.Test.stub(:req_stub, fn conn ->
      conn |> Plug.Conn.put_status(400) |> Req.Test.text("bad request")
    end)

    assert {:error, %Error{source: :http, retryable?: false} = error} =
             ReqClient.request(:auth_test, %{})

    assert error.code == :http_error
  end

  test "maps ok:false-without-error into a typed Slack error" do
    Req.Test.stub(:req_stub, fn conn ->
      Req.Test.json(conn, %{"ok" => false})
    end)

    assert {:error, %Error{code: :other, source: :slack, retryable?: false}} =
             ReqClient.request(:auth_test, %{})
  end

  test "returns the last error once retries are exhausted" do
    original = Application.get_env(:slack_go_go_go, :slack, [])
    Application.put_env(:slack_go_go_go, :slack, Keyword.put(original, :max_retries, 1))
    on_exit(fn -> Application.put_env(:slack_go_go_go, :slack, original) end)

    parent = self()

    Req.Test.stub(:req_stub, fn conn ->
      send(parent, :request_made)
      conn |> Plug.Conn.put_status(500) |> Req.Test.text("boom")
    end)

    assert {:error, %Error{code: :server_error, retryable?: true, source: :http}} =
             ReqClient.request(:auth_test, %{})

    # max_retries = 1 → 1 initial + 1 retry = 2 requests, then the last error is returned.
    assert_received :request_made
    assert_received :request_made
    refute_received :request_made
  end

  defp req_header(conn, name) do
    conn.req_headers
    |> Enum.find_value(fn {key, value} ->
      if String.downcase(to_string(key)) == name, do: value
    end)
  end
end
