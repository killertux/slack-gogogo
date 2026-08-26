defmodule SlackGoGoGo.Slack.Auth do
  @moduledoc """
  Holds the Slack credentials and the result of an eager `auth.test` validation.

  On boot (`init/1`) it reads the `:slack_go_go_go, :slack` config and picks a mode:

    * `:session` — both `session_token` and `session_cookie` are set (`xoxc`+`xoxd`).
    * `:bot` — only `bot_token` is set (`xoxb`).
    * unconfigured — no credentials; the app still boots (see `status/0`).

  When configured, it validates the session with `auth.test` right after boot
  (`handle_continue/2`) and stores the `user_id`/`team_id` (plus `user`/`team` names).
  A Slack auth or network failure never crashes the supervision tree — it is logged
  and surfaced through `status/0`/`me/0`.

  Header composition lives in `build_headers/3` and is cached in `:persistent_term`
  so the hot per-request path (`headers/0`) is a cheap read.
  """

  use GenServer

  alias SlackGoGoGo.Slack
  alias SlackGoGoGo.Slack.Api

  @headers_key {__MODULE__, :headers}

  defstruct mode: nil,
            token: nil,
            cookie: nil,
            user_id: nil,
            team_id: nil,
            user: nil,
            team: nil,
            status: :unconfigured

  @type status :: :unconfigured | :ok | {:error, term()}

  @type t :: %__MODULE__{
          mode: :session | :bot | nil,
          token: String.t() | nil,
          cookie: String.t() | nil,
          user_id: String.t() | nil,
          team_id: String.t() | nil,
          user: String.t() | nil,
          team: String.t() | nil,
          status: status()
        }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "The current auth `status` (`:unconfigured`, `:ok`, or `{:error, reason}`)."
  @spec status() :: status()
  def status, do: GenServer.call(__MODULE__, :status)

  @doc "Resolves the authenticated user's ids, or an error."
  @spec me() :: {:ok, %{user_id: String.t(), team_id: String.t()}} | {:error, term()}
  def me, do: GenServer.call(__MODULE__, :me)

  @doc "Resolves `:me` to the stored user id; passes concrete ids through unchanged."
  @spec resolve_user(:me | String.t()) :: String.t() | nil
  def resolve_user(:me), do: GenServer.call(__MODULE__, {:resolve_user, :me})
  def resolve_user(id) when is_binary(id), do: id

  @doc "The auth headers for the current mode (as a map). Empty when unconfigured."
  @spec headers() :: map()
  def headers, do: :persistent_term.get(@headers_key, %{})

  @doc "Human-facing auth info (mode, user name + id, team name + id)."
  @spec info() ::
          {:ok,
           %{
             mode: atom(),
             user: String.t(),
             user_id: String.t(),
             team: String.t(),
             team_id: String.t()
           }}
          | {:error, term()}
  def info, do: GenServer.call(__MODULE__, :info)

  @doc "Builds the auth header map for a given mode (`:session`, `:bot`, or other)."
  @spec build_headers(atom(), String.t() | nil, String.t() | nil) :: map()
  def build_headers(:session, token, cookie) when is_binary(token) and is_binary(cookie) do
    %{"Authorization" => "Bearer #{token}", "Cookie" => "d=#{cookie}"}
  end

  def build_headers(:bot, token, _cookie) when is_binary(token) do
    %{"Authorization" => "Bearer #{token}"}
  end

  def build_headers(_mode, _token, _cookie), do: %{}

  @impl true
  def init(_opts) do
    slack = Slack.config()
    {mode, token, cookie} = detect_mode(slack)
    :persistent_term.put(@headers_key, build_headers(mode, token, cookie))
    state = %__MODULE__{mode: mode, token: token, cookie: cookie, status: initial_status(mode)}
    {:ok, state, {:continue, :validate}}
  end

  @impl true
  def handle_continue(:validate, %__MODULE__{mode: nil} = state) do
    {:noreply, state}
  end

  def handle_continue(:validate, state) do
    result = safe_auth_test()

    case result do
      {:ok, %{user_id: user_id, team_id: team_id, user: user, team: team}} ->
        {:noreply,
         %{state | status: :ok, user_id: user_id, team_id: team_id, user: user, team: team}}

      {:error, reason} ->
        require Logger
        Logger.warning("Slack auth validation failed: #{inspect(reason)}")
        {:noreply, %{state | status: {:error, reason}}}
    end
  end

  # A raise from a request must never crash the Auth GenServer (and thus the tree);
  # turn any exception into an error status instead.
  defp safe_auth_test do
    Api.auth_test()
  rescue
    error -> {:error, "auth.test raised: #{Exception.message(error)}"}
  catch
    kind, reason -> {:error, "auth.test #{kind}: #{inspect(reason)}"}
  end

  @impl true
  def handle_call(:status, _from, state), do: {:reply, state.status, state}

  def handle_call(
        :me,
        _from,
        %__MODULE__{status: :ok, user_id: user_id, team_id: team_id} = state
      ) do
    {:reply, {:ok, %{user_id: user_id, team_id: team_id}}, state}
  end

  def handle_call(:me, _from, state), do: {:reply, {:error, state.status}, state}

  def handle_call({:resolve_user, :me}, _from, state), do: {:reply, state.user_id, state}

  def handle_call(:info, _from, %__MODULE__{status: :ok} = state) do
    {:reply,
     {:ok,
      %{
        mode: state.mode,
        user: state.user,
        user_id: state.user_id,
        team: state.team,
        team_id: state.team_id
      }}, state}
  end

  def handle_call(:info, _from, state), do: {:reply, {:error, state.status}, state}

  defp detect_mode(slack) do
    cond do
      is_binary(slack[:session_token]) and is_binary(slack[:session_cookie]) ->
        {:session, slack[:session_token], slack[:session_cookie]}

      is_binary(slack[:bot_token]) ->
        {:bot, slack[:bot_token], nil}

      true ->
        {nil, nil, nil}
    end
  end

  defp initial_status(nil), do: :unconfigured
  defp initial_status(_mode), do: :ok
end
