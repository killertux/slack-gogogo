defmodule SlackGoGoGo.Steps.HttpRequest do
  @moduledoc """
  `:http_request` — performs an arbitrary HTTP request with `Req.request/1`.

  Records `results[:http_status]` and `results[:http_body]` on a response (including
  4xx/5xx, since `http_errors: :return`), or `results[:http_error]` on a transport
  failure. Best-effort: always returns `{:ok, ctx}`. In dry-run it logs the intended
  request and skips the network call.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++
      [
        method: [
          type: {:in, [:get, :post, :put, :patch, :delete, :head, :options]},
          required: true
        ],
        url: [type: :string, required: true],
        headers: [type: :keyword_list, default: []],
        json: [type: :map],
        body: [type: :string]
      ]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    request_opts =
      [method: opts[:method], url: opts[:url], http_errors: :return, retry: false]
      |> maybe_put(:headers, opts[:headers])
      |> maybe_put(:json, opts[:json])
      |> maybe_put(:body, opts[:body])

    case do_request(ctx, request_opts) do
      {:ok, %{status: status, body: body}} ->
        {:ok,
         ctx
         |> Context.put_result(:http_status, status)
         |> Context.put_result(:http_body, body)}

      :ok ->
        {:ok, ctx}

      {:error, error} ->
        {:ok, Context.put_result(ctx, :http_error, error)}
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, _key, []), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp do_request(%Context{dry_run: true}, request_opts) do
    require Logger
    method = request_opts[:method] |> to_string() |> String.upcase()
    Logger.info("dry-run: would send #{method} #{request_opts[:url]}")
    :ok
  end

  defp do_request(_ctx, request_opts), do: Req.request(request_opts)
end
