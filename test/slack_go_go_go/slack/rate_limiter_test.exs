defmodule SlackGoGoGo.Slack.RateLimiterTest do
  use ExUnit.Case

  alias SlackGoGoGo.Slack.RateLimiter

  setup do
    original = Application.get_env(:slack_go_go_go, :slack, [])
    Application.put_env(:slack_go_go_go, :slack, Keyword.merge(original, rate: 1.0, burst: 3))
    on_exit(fn -> Application.put_env(:slack_go_go_go, :slack, original) end)
    :ok
  end

  test "grants a token immediately when one is available" do
    {:ok, state} = RateLimiter.init([])
    assert state.tokens == 3.0

    assert {:reply, :ok, state} =
             RateLimiter.handle_call({:await, deadline(10_000)}, {self(), :r}, state)

    assert state.tokens == 2.0
  end

  test "queues when no token is available and schedules a refill" do
    {:ok, state} = RateLimiter.init([])
    state = %{state | tokens: 0.0, last_refill: now_ms()}

    assert {:noreply, state} =
             RateLimiter.handle_call({:await, deadline(10_000)}, {self(), :r}, state)

    assert :queue.len(state.queue) == 1
    assert state.timer_ref != nil
  end

  test "grants to a live waiter when a token arrives" do
    {:ok, state0} = RateLimiter.init([])
    state0 = %{state0 | tokens: 0.0, last_refill: now_ms()}

    {:noreply, state} =
      RateLimiter.handle_call({:await, deadline(10_000)}, {self(), :live}, state0)

    # Simulate ~1s of elapsed time before the refill tick, so a token is minted.
    state = %{state | last_refill: now_ms() - 1_000}
    {:noreply, state} = RateLimiter.handle_info(:refill, state)

    assert_received {:live, :ok}
    assert state.tokens == 0.0
    assert :queue.is_empty(state.queue)
  end

  test "does not consume a token for a waiter whose call already expired" do
    {:ok, state0} = RateLimiter.init([])
    state0 = %{state0 | tokens: 0.0, last_refill: now_ms()}

    # A single waiter whose deadline is already in the past.
    {:noreply, state} =
      RateLimiter.handle_call({:await, deadline(-10_000)}, {self(), :expired}, state0)

    state = %{state | last_refill: now_ms() - 1_000}
    {:noreply, state} = RateLimiter.handle_info(:refill, state)

    # The expired waiter is dropped without consuming the (single) refilled token,
    # so the token is preserved for a future caller.
    assert state.tokens >= 1.0
    assert :queue.is_empty(state.queue)
    refute_received {:expired, :ok}
  end

  defp deadline(offset_ms), do: now_ms() + offset_ms
  defp now_ms, do: System.monotonic_time(:millisecond)
end
