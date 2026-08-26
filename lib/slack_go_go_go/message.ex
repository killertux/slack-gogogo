defmodule SlackGoGoGo.Message do
  @moduledoc """
  A normalised Slack message, shaped for the rule engine (M2).

  Both `conversations.history` and `conversations.replies` return message payloads
  that omit the parent channel; `from_slack/2` accepts a `:channel` opt so the caller
  (which always knows the channel) can inject it. The untouched Slack map is preserved
  in `:raw` for anything a later milestone needs.
  """

  defstruct ts: nil,
            user: nil,
            text: nil,
            thread_ts: nil,
            channel: nil,
            reactions: [],
            raw: nil

  @typedoc "A single emoji reaction on a message."
  @type reaction :: %{name: String.t(), users: [String.t()], count: pos_integer()}

  @type t :: %__MODULE__{
          ts: String.t() | nil,
          user: String.t() | nil,
          text: String.t() | nil,
          thread_ts: String.t() | nil,
          channel: String.t() | nil,
          reactions: [reaction()],
          raw: map() | nil
        }

  @doc """
  Normalises a Slack message payload into a `%Message{}`.

  ## Options

    * `:channel` — the channel id, injected when the payload omits it (history/replies).
  """
  def from_slack(map, opts \\ []) when is_map(map) do
    %__MODULE__{
      ts: map["ts"],
      user: map["user"],
      text: map["text"],
      thread_ts: map["thread_ts"],
      channel: Keyword.get(opts, :channel),
      reactions: from_reactions(map["reactions"] || []),
      raw: map
    }
  end

  defp from_reactions(reactions) when is_list(reactions) do
    Enum.map(reactions, &normalize_reaction/1)
  end

  defp normalize_reaction(%{"name" => name} = reaction) do
    %{
      name: name,
      users: reaction["users"] || [],
      count: reaction["count"] || 0
    }
  end

  defp normalize_reaction(_other), do: %{name: nil, users: [], count: 0}
end
