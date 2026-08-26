defmodule SlackGoGoGo.Slack.Api do
  @moduledoc """
  Thin, typed wrappers over the Slack Web API.

  Each function calls `SlackGoGoGo.Slack.client().request/2` and reshapes the raw
  `ok: true` body. `history/2` and `replies/3` drain cursors via
  `SlackGoGoGo.Slack.Pagination` and normalise payloads into `%SlackGoGoGo.Message{}`.
  """

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Slack
  alias SlackGoGoGo.Slack.{Auth, Pagination}

  @doc "`auth.test` — resolves the authenticated user/team."
  @spec auth_test() ::
          {:ok, %{user_id: String.t(), team_id: String.t(), team: String.t(), user: String.t()}}
          | {:error, Slack.Error.t()}
  def auth_test do
    with {:ok, body} <- request(:auth_test, %{}) do
      {:ok,
       %{
         user_id: body["user_id"],
         team_id: body["team_id"],
         team: body["team"],
         user: body["user"]
       }}
    end
  end

  @doc "`users.info` — returns the user map."
  @spec users_info(:me | String.t()) :: {:ok, map()} | {:error, term()}
  def users_info(user) do
    with {:ok, body} <- request(:users_info, %{"user" => Auth.resolve_user(user)}) do
      {:ok, body["user"]}
    end
  end

  @doc """
  `conversations.history` — drains pages and returns normalised messages.

  `opts` may carry `:limit`, `:max_pages`, and the time-window bounds `:oldest` /
  `:latest` (both Slack `ts` strings; `oldest` is exclusive, `latest` inclusive).
  """
  @spec history(String.t(), keyword()) ::
          {:ok, [Message.t()], %{pages: pos_integer(), truncated: boolean()}} | {:error, term()}
  def history(channel, opts \\ []) do
    fetch = fn cursor ->
      params =
        %{"channel" => channel}
        |> maybe_put("cursor", cursor)
        |> maybe_put("limit", opts[:limit])
        |> maybe_put("oldest", opts[:oldest])
        |> maybe_put("latest", opts[:latest])

      with {:ok, body} <- request(:conversations_history, params) do
        messages = Enum.map(body["messages"] || [], &Message.from_slack(&1, channel: channel))

        {:ok, messages, page_meta(body)}
      end
    end

    Pagination.paginate(fetch, Keyword.get(opts, :max_pages, Pagination.default_max_pages()))
  end

  @doc "`conversations.replies` — drains pages of a thread root."
  @spec replies(String.t(), String.t(), keyword()) ::
          {:ok, [Message.t()], %{pages: pos_integer(), truncated: boolean()}} | {:error, term()}
  def replies(channel, thread_ts, opts \\ []) do
    fetch = fn cursor ->
      params =
        %{"channel" => channel, "ts" => thread_ts}
        |> maybe_put("cursor", cursor)

      with {:ok, body} <- request(:conversations_replies, params) do
        messages = Enum.map(body["messages"] || [], &Message.from_slack(&1, channel: channel))
        {:ok, messages, page_meta(body)}
      end
    end

    Pagination.paginate(fetch, Keyword.get(opts, :max_pages, Pagination.default_max_pages()))
  end

  @doc "`reactions.add`."
  @spec add_reaction(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def add_reaction(name, channel, ts) do
    params = %{"name" => name, "channel" => channel, "timestamp" => ts}

    with {:ok, _body} <- request(:reactions_add, params) do
      :ok
    end
  end

  @doc "`reactions.remove`."
  @spec remove_reaction(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def remove_reaction(name, channel, ts) do
    params = %{"name" => name, "channel" => channel, "timestamp" => ts}

    with {:ok, _body} <- request(:reactions_remove, params) do
      :ok
    end
  end

  @doc "`chat.postMessage`."
  @spec post_message(String.t(), String.t(), keyword()) ::
          {:ok, %{ts: String.t(), channel: String.t()}} | {:error, term()}
  def post_message(channel, text, opts \\ []) do
    params =
      %{"channel" => channel, "text" => text}
      |> merge_opts(opts)

    with {:ok, body} <- request(:chat_post_message, params) do
      {:ok, %{ts: body["ts"], channel: channel}}
    end
  end

  defp request(method, params), do: Slack.client().request(method, params)

  defp page_meta(body) do
    %{
      has_more: body["has_more"],
      next_cursor: get_in(body, ["response_metadata", "next_cursor"])
    }
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp merge_opts(params, opts) do
    Enum.reduce(opts, params, fn {key, value}, acc -> Map.put(acc, to_string(key), value) end)
  end
end
