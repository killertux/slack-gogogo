defmodule SlackGoGoGo.Slack.Pagination do
  @moduledoc """
  Drains Slack cursor pagination.

  `paginate/2` takes a `fetch` function `(cursor | nil) -> {:ok, items, meta} |
  {:error, _}` where `meta` is `%{has_more: boolean, next_cursor: String.t() | nil}`.
  It walks `next_cursor` while `has_more` is true and the page budget remains, and
  returns `{:ok, items, %{pages: n, truncated: boolean}}` — `truncated: true` when the
  `max_pages` budget was hit.

  Both `SlackGoGoGo.Slack.Api.history/2` and `Api.replies/3` use this under the hood.
  """

  @default_max_pages 50

  @spec default_max_pages() :: 50
  def default_max_pages, do: @default_max_pages

  @spec paginate((term() -> {:ok, [term()], map()} | {:error, term()}), pos_integer()) ::
          {:ok, [term()], %{pages: pos_integer(), truncated: boolean()}} | {:error, term()}
  def paginate(fetch, max_pages \\ @default_max_pages)
      when is_function(fetch, 1) and is_integer(max_pages) and max_pages > 0 do
    do_paginate(fetch, nil, 0, max_pages, [])
  end

  defp do_paginate(_fetch, _cursor, pages, max_pages, acc) when pages >= max_pages do
    {:ok, acc, %{pages: pages, truncated: true}}
  end

  defp do_paginate(fetch, cursor, pages, max_pages, acc) do
    case fetch.(cursor) do
      {:ok, items, %{has_more: true, next_cursor: next_cursor}}
      when is_binary(next_cursor) and next_cursor != "" ->
        do_paginate(fetch, next_cursor, pages + 1, max_pages, acc ++ items)

      # has_more is set but the server gave us no usable cursor: items remain unread.
      {:ok, items, %{has_more: true}} ->
        {:ok, acc ++ items, %{pages: pages + 1, truncated: true}}

      {:ok, items, _meta} ->
        {:ok, acc ++ items, %{pages: pages + 1, truncated: false}}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
