defmodule SlackGoGoGo.Slack.RateLimiter do
  @moduledoc """
  A minimal global token bucket that paces requests to the Slack API.

  `rate` is requests/second and `burst` is the max burst size, both read from the
  `:slack` config. `await/1` blocks the caller until a token is available, returning
  `:ok`, or `{:error, :timeout}` if the caller gives up before a token is granted.

  Waiters are served FIFO by a single refill timer. A waiter whose `GenServer.call`
  ran out of time is skipped (without consuming a token) rather than being granted a
  token it can no longer accept, so an expired/busy caller never leaks tokens. A
  single, global instance is plenty for a personal bot.
  """

  use GenServer

  alias SlackGoGoGo.Slack

  @default_timeout 30_000

  @type t :: %{
          rate: float(),
          burst: float(),
          tokens: float(),
          last_refill: integer(),
          queue: :queue.queue(),
          timer_ref: reference() | nil
        }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Blocks until a token is available. Returns `:ok` or `{:error, :timeout}`."
  @spec await(non_neg_integer()) :: :ok | {:error, :timeout}
  def await(timeout \\ @default_timeout) do
    deadline = now_ms() + timeout
    # The +1 gives the server one extra ms to observe that the deadline has passed.
    GenServer.call(__MODULE__, {:await, deadline}, timeout + 1)
  catch
    :exit, {:timeout, _} -> {:error, :timeout}
  end

  @impl true
  def init(_opts) do
    rate = Slack.config(:rate, 1.0)
    burst = Slack.config(:burst, 3)

    state = %{
      rate: rate,
      burst: burst,
      tokens: burst * 1.0,
      last_refill: now_ms(),
      queue: :queue.new(),
      timer_ref: nil
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:await, deadline}, from, state) do
    state = refill(state)

    if state.tokens >= 1.0 and :queue.is_empty(state.queue) do
      {:reply, :ok, %{state | tokens: state.tokens - 1.0}}
    else
      queue = :queue.in({from, deadline}, state.queue)
      {:noreply, ensure_timer(%{state | queue: queue})}
    end
  end

  @impl true
  def handle_info(:refill, state) do
    state = state |> refill() |> grant_waiters() |> clear_timer()

    if :queue.is_empty(state.queue) do
      {:noreply, state}
    else
      {:noreply, ensure_timer(state)}
    end
  end

  # Grants tokens to pending waiters in FIFO order. Waiters whose caller has died or
  # whose deadline has passed are dropped without consuming a token.
  defp grant_waiters(state), do: drain_queue(state)

  defp drain_queue(state) do
    if state.tokens < 1.0 or :queue.is_empty(state.queue) do
      state
    else
      {{:value, {from, deadline}}, rest} = :queue.out(state.queue)

      if Process.alive?(elem(from, 0)) and now_ms() < deadline do
        GenServer.reply(from, :ok)
        drain_queue(%{state | tokens: state.tokens - 1.0, queue: rest})
      else
        # Expired or dead caller: drop it, keep its token for the next waiter.
        drain_queue(%{state | queue: rest})
      end
    end
  end

  defp ensure_timer(%{timer_ref: nil} = state) do
    if :queue.is_empty(state.queue) do
      state
    else
      %{state | timer_ref: Process.send_after(self(), :refill, wait_ms(state))}
    end
  end

  defp ensure_timer(state), do: state

  defp clear_timer(%{timer_ref: nil} = state), do: state
  defp clear_timer(state), do: %{state | timer_ref: nil}

  defp refill(state) do
    elapsed = max(now_ms() - state.last_refill, 0)
    tokens = min(state.burst, state.tokens + elapsed / 1000 * state.rate)
    %{state | tokens: tokens, last_refill: now_ms()}
  end

  defp wait_ms(state) do
    missing = max(1.0 - state.tokens, 0.0)
    ceil(missing / state.rate * 1000)
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
