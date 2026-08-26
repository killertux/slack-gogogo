defmodule SlackGoGoGo.Slack do
  @moduledoc """
  Configuration accessors and client resolution for the Slack transport.

  All behaviour is driven by the `:slack_go_go_go, :slack` config key, which mixes
  the client knobs from `config/config.exs` with the secrets from `config/runtime.exs`.
  """

  alias SlackGoGoGo.Slack.ReqClient

  @defaults [
    base_url: "https://slack.com/api/",
    timeout: 15_000,
    max_retries: 3,
    rate: 1.0,
    burst: 3,
    max_pages: 50
  ]

  @doc "Returns the whole `:slack` config as a keyword list (defaults merged)."
  def config do
    Keyword.merge(@defaults, Application.get_env(:slack_go_go_go, :slack, []))
  end

  @doc "Returns a single config value, falling back to `default`."
  def config(key, default \\ nil) when is_atom(key) do
    Keyword.get(config(), key, default)
  end

  @doc "Returns the client module to use for requests."
  def client do
    config(:client, ReqClient)
  end

  @doc "The Slack Web API base URL, without a trailing method path."
  def base_url, do: config(:base_url)
end
