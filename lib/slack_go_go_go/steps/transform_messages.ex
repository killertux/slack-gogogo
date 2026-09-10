defmodule SlackGoGoGo.Steps.TransformMessages do
  @moduledoc """
  `:transform_messages` — transforms the text of each message in the current set.

  `text:` accepts a keyword list of operations applied in order to `msg.text`:

    * `regex: %Regex{}` — replaces `text` with the first capture group if present,
      otherwise the full match. When a message does not match, its `text` becomes
      `nil` (downstream steps such as `:slack_forward_messages` already skip empty
      text).

  Additional operations can be added here; each is a pure `msg -> msg` function
  that manipulates `msg.text`, so the step stays reusable across any consumer.
  """

  @behaviour SlackGoGoGo.Workflow.Step

  alias SlackGoGoGo.Workflow.Context
  alias SlackGoGoGo.Workflow.Step

  @impl true
  def schema do
    Step.common_options() ++ [text: [type: :keyword_list]]
  end

  @impl true
  def run(%Context{} = ctx, opts) do
    text_ops = opts[:text] || []
    messages = Enum.map(ctx.messages, &apply_text_ops(&1, text_ops))
    {:ok, Context.put_messages(ctx, messages)}
  end

  defp apply_text_ops(msg, ops) do
    Enum.reduce(ops, msg, fn
      {:regex, %Regex{} = re}, msg ->
        case Regex.run(re, msg.text || "") do
          nil -> %{msg | text: nil}
          [full] -> %{msg | text: full}
          [_full, first_capture | _] -> %{msg | text: first_capture}
        end

      {_name, _arg}, msg ->
        msg
    end)
  end
end
