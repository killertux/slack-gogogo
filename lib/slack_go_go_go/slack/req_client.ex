defmodule SlackGoGoGo.Slack.ReqClient do
  @moduledoc """
  The `Req`-backed implementation of `SlackGoGoGo.Slack.Client`.

  Requests are POSTs to `base_url <> "<method>"` with a JSON body and the auth headers
  from `SlackGoGoGo.Slack.Auth`. Because Slack returns HTTP 200 for most API errors,
  success is decided by the response body's `ok` field. Transient failures (429/5xx,
  network errors) are retried up to `max_retries` with exponential backoff + jitter,
  honouring a `Retry-After` header when present. Every request is paced through
  `SlackGoGoGo.Slack.RateLimiter`.
  """

  @behaviour SlackGoGoGo.Slack.Client

  alias SlackGoGoGo.Slack.{Auth, Error, RateLimiter}

  @retry_base_ms 250
  @max_backoff_ms 5_000

  @method_paths %{
    auth_test: "auth.test",
    users_info: "users.info",
    conversations_history: "conversations.history",
    conversations_replies: "conversations.replies",
    reactions_add: "reactions.add",
    reactions_remove: "reactions.remove",
    chat_post_message: "chat.postMessage"
  }

  @impl true
  def request(method, params) when is_map(params) do
    case RateLimiter.await() do
      :ok ->
        request_with_retry(method, params, 0)

      {:error, :timeout} ->
        {:error,
         Error.new(
           code: :rate_limited,
           message: "rate limiter timeout",
           retryable?: true,
           source: :slack
         )}
    end
  end

  defp request_with_retry(method, params, attempt) do
    limit = max_retries()

    case do_request(method, params) do
      {:retry, _error, retry_after_ms} when attempt < limit ->
        Process.sleep(backoff_ms(attempt, retry_after_ms))
        request_with_retry(method, params, attempt + 1)

      {:retry, error, _retry_after_ms} ->
        {:error, error}

      {:ok, body} ->
        {:ok, body}

      {:error, error} ->
        {:error, error}
    end
  end

  defp do_request(method, params) do
    url = SlackGoGoGo.Slack.base_url() <> Map.fetch!(@method_paths, method)

    opts =
      [
        url: url,
        method: :post,
        headers: request_headers(),
        body: Jason.encode!(params),
        receive_timeout: SlackGoGoGo.Slack.config(:timeout, 15_000),
        # Req retries internally by default; we own retry here.
        retry: false,
        redirect: false,
        # Return 4xx/5xx responses instead of raising (we inspect the body).
        http_errors: :return
      ]
      |> maybe_put_plug()

    case Req.request(opts) do
      {:ok, %{status: status, body: body, headers: resp_headers}} ->
        classify(status, body, resp_headers)

      {:error, %Req.TransportError{reason: reason}} ->
        {:retry, Error.from_network(reason), nil}

      {:error, error} ->
        {:retry, Error.from_network(error), nil}
    end
  end

  defp classify(status, body, _resp_headers) when status in 200..299 do
    case body do
      %{"ok" => false, "error" => error} -> handle_slack_error(error)
      %{"ok" => false} -> {:error, Error.from_slack_error("unknown_error")}
      %{"ok" => true} = ok_body -> {:ok, ok_body}
      %{} = body -> {:ok, body}
      _other -> {:error, Error.from_http(status, body)}
    end
  end

  defp classify(status, body, resp_headers) when status == 429 do
    {:retry, Error.from_http(status, body), retry_after_ms(resp_headers)}
  end

  defp classify(status, body, _resp_headers) when status >= 500 do
    {:retry, Error.from_http(status, body), nil}
  end

  defp classify(status, body, _resp_headers) do
    {:error, Error.from_http(status, body)}
  end

  defp handle_slack_error(error) do
    err = Error.from_slack_error(error)
    if err.retryable?, do: {:retry, err, nil}, else: {:error, err}
  end

  defp request_headers do
    Auth.headers()
    |> Map.put("Content-Type", "application/json; charset=utf-8")
  end

  defp maybe_put_plug(opts) do
    case SlackGoGoGo.Slack.config(:plug) do
      nil -> opts
      plug -> Keyword.put(opts, :plug, plug)
    end
  end

  defp retry_after_ms(headers) do
    case Map.get(headers, "retry-after") do
      [value | _] -> parse_seconds(value)
      value when is_binary(value) -> parse_seconds(value)
      _ -> nil
    end
  end

  defp parse_seconds(value) when is_integer(value), do: value * 1000

  defp parse_seconds(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {seconds, _rest} when seconds >= 0 -> seconds * 1000
      _ -> nil
    end
  end

  defp backoff_ms(attempt, retry_after_ms) do
    case retry_after_ms do
      ms when is_integer(ms) and ms >= 0 -> ms
      _ -> base_backoff(attempt)
    end
  end

  defp base_backoff(attempt) do
    base = @retry_base_ms * Integer.pow(2, attempt)
    min(base + :rand.uniform(100), @max_backoff_ms)
  end

  defp max_retries, do: SlackGoGoGo.Slack.config(:max_retries, 3)
end
