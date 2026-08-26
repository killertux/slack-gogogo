defmodule SlackGoGoGo.Slack.Error do
  @moduledoc """
  A typed error returned by the Slack client.

  Errors carry a machine-friendly `:code`, a human-readable `:message`, whether the
  failure is `:retryable?`, and which `:source` it came from:

    * `:slack` — a Slack Web API `"error"` string (e.g. `invalid_auth`).
    * `:http` — an HTTP status we couldn't classify (`from_http/2`).
    * `:network` — a transport/connection failure (`from_network/1`).

  Use it either as a `raise`-able exception (`#{inspect(__MODULE__)}` implements
  `exception/1`) or as a plain struct returned in `{:error, %__MODULE__{}}` tuples.
  """

  defexception [:code, :message, :retryable?, :source]

  @type t :: %__MODULE__{
          code: atom(),
          message: String.t(),
          retryable?: boolean(),
          source: :slack | :http | :network
        }

  @retryable_slack_codes [:ratelimited, :internal_error, :fatal_error, :service_unavailable]

  @doc """
  `raise`/`exception/1` constructor. Accepts a keyword list or a map.
  """
  @impl true
  def exception(opts) do
    new(opts)
  end

  @doc "Builds a plain `%__MODULE__{}` for `{:error, _}` returns."
  def new(opts) when is_map(opts), do: new(Map.to_list(opts))

  def new(opts) when is_list(opts) do
    %__MODULE__{
      code: Keyword.get(opts, :code, :unknown),
      message: Keyword.get(opts, :message, "unknown error"),
      retryable?: Keyword.get(opts, :retryable?, false),
      source: Keyword.get(opts, :source, :slack)
    }
  end

  @doc "Maps a Slack API `error` string to a typed `%__MODULE__{}` with `:slack` source."
  def from_slack_error(error) when is_binary(error) do
    code = slack_code(error)

    %__MODULE__{
      code: code,
      message: error,
      retryable?: code in @retryable_slack_codes,
      source: :slack
    }
  end

  @doc "Builds an `:http`-sourced error from a `status` (`Integer`) and `body`."
  def from_http(status, body) when is_integer(status) do
    %__MODULE__{
      code: http_code(status),
      message: "HTTP #{status}: #{inspect(body)}",
      retryable?: status == 429 or status >= 500,
      source: :http
    }
  end

  @doc "Builds a `:network`-sourced, retryable error from a transport `reason`."
  def from_network(reason) do
    %__MODULE__{
      code: :network_error,
      message: "network error: #{inspect(reason)}",
      retryable?: true,
      source: :network
    }
  end

  defp slack_code("invalid_auth"), do: :invalid_auth
  defp slack_code("account_inactive"), do: :account_inactive
  defp slack_code("ratelimited"), do: :ratelimited
  defp slack_code("channel_not_found"), do: :channel_not_found
  defp slack_code("not_in_channel"), do: :not_in_channel
  defp slack_code("already_reacted"), do: :already_reacted
  defp slack_code("too_many_emoji"), do: :too_many_emoji
  defp slack_code("invalid_arguments"), do: :invalid_arguments
  defp slack_code("missing_scope"), do: :missing_scope
  defp slack_code("is_archived"), do: :is_archived
  defp slack_code("internal_error"), do: :internal_error
  defp slack_code("fatal_error"), do: :fatal_error
  defp slack_code("service_unavailable"), do: :service_unavailable
  defp slack_code("method_not_supported"), do: :method_not_supported
  defp slack_code(_), do: :other

  defp http_code(429), do: :rate_limited
  defp http_code(status) when status >= 500, do: :server_error
  defp http_code(_status), do: :http_error
end
