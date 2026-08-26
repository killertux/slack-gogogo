defmodule SlackGoGoGo.Steps.HttpRequestTest do
  use ExUnit.Case

  import ExUnit.CaptureLog

  alias SlackGoGoGo.Steps.HttpRequest
  alias SlackGoGoGo.Workflow.Context

  setup do
    Req.default_options(plug: {Req.Test, :http_stub})
    on_exit(fn -> Req.default_options([]) end)
    :ok
  end

  test "records http_status and http_body on success" do
    Req.Test.stub(:http_stub, fn conn ->
      Req.Test.json(conn, %{"hello" => "world"})
    end)

    assert {:ok, ctx} = HttpRequest.run(Context.new(), method: :get, url: "https://example.com")
    assert ctx.results[:http_status] == 200
    assert ctx.results[:http_body] == %{"hello" => "world"}
  end

  test "records http_status for a non-2xx response instead of raising" do
    Req.Test.stub(:http_stub, fn conn ->
      conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"error" => "missing"})
    end)

    assert {:ok, ctx} = HttpRequest.run(Context.new(), method: :get, url: "https://example.com/x")
    assert ctx.results[:http_status] == 404
    assert ctx.results[:http_body] == %{"error" => "missing"}
  end

  test "records http_error on a transport failure" do
    Req.Test.stub(:http_stub, fn conn ->
      Req.Test.transport_error(conn, :timeout)
    end)

    assert {:ok, ctx} = HttpRequest.run(Context.new(), method: :get, url: "https://example.com")
    assert %Req.TransportError{reason: :timeout} = ctx.results[:http_error]
  end

  test "dry_run logs the intended request and makes no network call" do
    ctx = Context.new(dry_run: true)

    log =
      capture_log(fn ->
        assert {:ok, ctx} =
                 HttpRequest.run(ctx,
                   method: :post,
                   url: "https://example.com",
                   json: %{"a" => 1}
                 )

        assert ctx.results == %{}
      end)

    assert log =~ "dry-run: would send POST https://example.com"
  end

  test "schemas require method and url" do
    schema = HttpRequest.schema()
    assert {:error, _} = NimbleOptions.validate([url: "https://example.com"], schema)

    assert {:error, _} =
             NimbleOptions.validate([method: :bogus, url: "https://example.com"], schema)

    assert {:ok, _} = NimbleOptions.validate([method: :get, url: "https://example.com"], schema)
  end
end
