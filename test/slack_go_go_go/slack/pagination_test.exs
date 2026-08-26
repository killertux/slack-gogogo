defmodule SlackGoGoGo.Slack.PaginationTest do
  use ExUnit.Case

  alias SlackGoGoGo.Slack.Pagination

  test "drains cursors until has_more is false" do
    fetch = fn
      nil -> {:ok, [:a], %{has_more: true, next_cursor: "c1"}}
      "c1" -> {:ok, [:b], %{has_more: true, next_cursor: "c2"}}
      "c2" -> {:ok, [:c], %{has_more: false, next_cursor: nil}}
    end

    assert {:ok, [:a, :b, :c], %{pages: 3, truncated: false}} = Pagination.paginate(fetch, 10)
  end

  test "stops at max_pages and reports truncated" do
    fetch = fn _cursor -> {:ok, [1], %{has_more: true, next_cursor: "next"}} end

    assert {:ok, [1, 1, 1], %{pages: 3, truncated: true}} = Pagination.paginate(fetch, 3)
  end

  test "propagates fetch errors" do
    fetch = fn
      nil -> {:ok, [1], %{has_more: true, next_cursor: "c"}}
      "c" -> {:error, :boom}
    end

    assert {:error, :boom} = Pagination.paginate(fetch, 10)
  end

  test "reports truncated when has_more is true but the cursor is blank" do
    fetch = fn nil -> {:ok, [1], %{has_more: true, next_cursor: nil}} end
    assert {:ok, [1], %{pages: 1, truncated: true}} = Pagination.paginate(fetch, 10)
  end

  test "defaults max_pages to 50" do
    fetch = fn _cursor -> {:ok, [1], %{has_more: true, next_cursor: "next"}} end
    assert {:ok, [1 | _], %{pages: 50, truncated: true}} = Pagination.paginate(fetch)
  end
end
