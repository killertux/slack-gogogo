defmodule SlackGoGoGo.Slack.Client do
  @moduledoc """
  The client behaviour. Implementations perform a single Slack Web API call.

  Slack returns HTTP 200 with `{"ok": false, "error": ...}` for most API errors, so
  it is the *response body's* `ok` field — not the HTTP status — that determines
  success. Implementations return `{:ok, body}` only when `ok` is true.
  """

  alias SlackGoGoGo.Slack.Error

  @typedoc "The fixed, known set of Slack methods this client speaks."
  @type method ::
          :auth_test
          | :users_info
          | :conversations_history
          | :conversations_replies
          | :reactions_add
          | :reactions_remove
          | :chat_post_message

  @callback request(method(), map()) :: {:ok, map()} | {:error, Error.t()}

  @methods [
    :auth_test,
    :users_info,
    :conversations_history,
    :conversations_replies,
    :reactions_add,
    :reactions_remove,
    :chat_post_message
  ]

  @doc "The source of truth for the supported Slack methods."
  def methods, do: @methods
end
