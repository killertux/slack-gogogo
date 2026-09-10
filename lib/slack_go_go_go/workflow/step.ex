defmodule SlackGoGoGo.Workflow.Step do
  @moduledoc """
  The step behaviour, registry, and shared helpers.

  A `Step` is a stateless function of `(context, options) -> {:ok, context} |
  {:error, term}`. Each built-in step declares a `nimble_options` `schema/0` so the
  M5 DSL config loader can validate options at load time. The registry maps a
  workflow type (atom) to its implementing module; `resolve!/1` fails fast on an
  unknown type.

  Steps are pure functions only — no supervised children, no runner, no scheduler.
  The `:on_error` option is declared here and validated, but enforced by the M4
  runner.
  """

  alias SlackGoGoGo.Slack.Auth
  alias SlackGoGoGo.Workflow.Context

  @callback run(context :: Context.t(), options :: map()) ::
              {:ok, Context.t()} | {:error, term()}

  @callback schema() :: keyword()

  # Shared, runner-read option (M4 enforces continue/halt; steps ignore it).
  @common [on_error: [type: {:in, [:continue, :halt]}, default: :halt]]

  @steps %{
    slack_fetch_messages: SlackGoGoGo.Steps.Slack.FetchMessages,
    slack_fetch_thread_replies: SlackGoGoGo.Steps.Slack.FetchThreadReplies,
    filter: SlackGoGoGo.Steps.Filter,
    transform: SlackGoGoGo.Steps.Transform,
    slack_add_reaction: SlackGoGoGo.Steps.Slack.AddReaction,
    slack_remove_reaction: SlackGoGoGo.Steps.Slack.RemoveReaction,
    slack_post_message: SlackGoGoGo.Steps.Slack.PostMessage,
    slack_reply_in_thread: SlackGoGoGo.Steps.Slack.ReplyInThread,
    slack_forward_messages: SlackGoGoGo.Steps.Slack.ForwardMessages,
    transform_messages: SlackGoGoGo.Steps.TransformMessages,
    http_request: SlackGoGoGo.Steps.HttpRequest,
    log: SlackGoGoGo.Steps.Log
  }

  @doc "All registered workflow step types."
  @spec types() :: [atom()]
  def types, do: Map.keys(@steps)

  @doc "Resolves a type to its implementing module. Raises on an unknown type."
  @spec resolve!(atom()) :: module()
  def resolve!(type), do: Map.fetch!(@steps, type)

  @doc "The shared, runner-read option added to every step's schema."
  @spec common_options() :: keyword()
  def common_options, do: @common

  @doc """
  Builds the `env` map for rule evaluation, resolving each key with overrides.

  `vars.me` / `vars.now` / `vars.channels` and `state.thread_roots` override the
  live values, so tests can stay hermetic without starting the Auth GenServer.
  """
  @spec build_env(Context.t()) :: map()
  def build_env(%Context{} = ctx) do
    %{
      me: resolve_me(ctx),
      now: Map.get(ctx.vars, :now) || DateTime.utc_now(),
      thread_roots: Map.get(ctx.state, :thread_roots) || %{},
      channels: Map.get(ctx.vars, :channels) || %{}
    }
  end

  # An explicit `vars.me` (even nil) is honoured verbatim; only an *absent* key
  # falls back to the Auth GenServer. This keeps `:me` resolveable in tests without
  # starting Auth while still honouring an intentional "no me" override.
  defp resolve_me(%Context{} = ctx) do
    case Map.fetch(ctx.vars, :me) do
      {:ok, me} -> me
      :error -> safe_me()
    end
  end

  defp safe_me do
    Auth.resolve_user(:me)
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end
end
