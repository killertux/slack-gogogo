defmodule SlackGoGoGo.Rules.PredicateTest do
  use ExUnit.Case

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules
  alias SlackGoGoGo.Rules.Predicate

  defp msg(overrides \\ []) do
    base = [
      ts: "1700000000.000100",
      user: "U1",
      text: "hello",
      thread_ts: nil,
      channel: "C1",
      reactions: []
    ]

    struct(Message, Keyword.merge(base, overrides))
  end

  defp env(overrides \\ []) do
    Rules.default_env() |> Map.merge(Enum.into(overrides, %{}))
  end

  describe "has_reaction / missing_reaction" do
    test "has_reaction matches a bare reaction name" do
      m = msg(reactions: [%{name: "eyes", users: ["U1"], count: 1}])
      assert Rules.eval(Rules.has_reaction("eyes"), m, env())
      refute Rules.eval(Rules.has_reaction("done"), m, env())
    end

    test "missing_reaction is the negation" do
      m = msg(reactions: [%{name: "eyes", users: ["U1"], count: 1}])
      assert Rules.eval(Rules.missing_reaction("done"), m, env())
      refute Rules.eval(Rules.missing_reaction("eyes"), m, env())
    end

    test "handles nil reactions" do
      m = msg(reactions: nil)
      refute Rules.eval(Rules.has_reaction("eyes"), m, env())
      assert Rules.eval(Rules.missing_reaction("eyes"), m, env())
    end
  end

  describe "text_matches" do
    test "matches message text" do
      assert Rules.eval(Rules.text_matches(~r/ell/), msg(), env())
      refute Rules.eval(Rules.text_matches(~r/z/), msg(), env())
    end

    test "nil text matches nothing" do
      refute Rules.eval(Rules.text_matches(~r/ell/), msg(text: nil), env())
    end
  end

  describe "thread_root_matches" do
    test "a root message matches against itself" do
      m = msg(ts: "1700000000.000100", thread_ts: nil, text: "migration plan")
      assert Rules.eval(Rules.thread_root_matches(~r/migration/i), m, env())
    end

    test "a reply looks its root up in env.thread_roots" do
      root = msg(ts: "1700000000.000100", thread_ts: nil, text: "migration done")
      reply = msg(ts: "1700000001.000100", thread_ts: "1700000000.000100", text: "reply")
      e = env(thread_roots: %{"1700000000.000100" => root})

      assert Rules.eval(Rules.thread_root_matches(~r/migration/i), reply, e)
      refute Rules.eval(Rules.thread_root_matches(~r/zzz/i), reply, e)
    end

    test "a reply with a missing root does not match" do
      reply = msg(ts: "1700000001.000100", thread_ts: "1700000000.000100", text: "reply")
      refute Rules.eval(Rules.thread_root_matches(~r/migration/i), reply, env(thread_roots: %{}))
    end
  end

  describe "author_is" do
    test "resolves :me via env.me" do
      assert Rules.eval(Rules.author_is(:me), msg(user: "U1"), env(me: "U1"))
      refute Rules.eval(Rules.author_is(:me), msg(user: "U2"), env(me: "U1"))
    end

    test "compares a concrete id directly" do
      assert Rules.eval(Rules.author_is("U2"), msg(user: "U2"), env())
      refute Rules.eval(Rules.author_is("U2"), msg(user: "U1"), env())
    end

    test "author_is(:me) does not match when env.me is unset" do
      # A userless (e.g. bot) message must not match :me just because both are nil.
      refute Rules.eval(Rules.author_is(:me), msg(user: nil), env(me: nil))
      refute Rules.eval(Rules.author_is(:me), msg(user: "U2"), env())
    end
  end

  describe "is_thread_root" do
    test "a message with no thread_ts is a root" do
      assert Rules.eval(Rules.is_thread_root(true), msg(thread_ts: nil), env())
      refute Rules.eval(Rules.is_thread_root(false), msg(thread_ts: nil), env())
    end

    test "a message whose thread_ts equals its ts is a root" do
      m = msg(thread_ts: "1700000000.000100", ts: "1700000000.000100")
      assert Rules.eval(Rules.is_thread_root(true), m, env())
    end

    test "a reply is not a root" do
      m = msg(thread_ts: "1700000000.000100", ts: "1700000001.000100")
      assert Rules.eval(Rules.is_thread_root(false), m, env())
      refute Rules.eval(Rules.is_thread_root(true), m, env())
    end
  end

  describe "newer_than / older_than" do
    # env.now is 1h after the default ts (1700000000).
    @now DateTime.from_unix!(1_700_003_600)

    test "newer_than is true when ts is after the cutoff" do
      e = env(now: @now)
      assert Rules.eval(Rules.newer_than("90m"), msg(), e)
      refute Rules.eval(Rules.newer_than("30m"), msg(), e)
    end

    test "older_than is true when ts is before the cutoff" do
      e = env(now: @now)
      assert Rules.eval(Rules.older_than("30m"), msg(), e)
      refute Rules.eval(Rules.older_than("3h"), msg(), e)
    end

    test "nil ts makes time predicates false" do
      e = env(now: @now)
      refute Rules.eval(Rules.newer_than("1s"), msg(ts: nil), e)
      refute Rules.eval(Rules.older_than("1s"), msg(ts: nil), e)
    end
  end

  describe "in_channel" do
    test "resolves a #name via env.channels" do
      e = env(channels: %{"#general" => "C1"})
      assert Rules.eval(Rules.in_channel("#general"), msg(channel: "C1"), e)
      refute Rules.eval(Rules.in_channel("#random"), msg(channel: "C1"), e)
    end

    test "compares a channel id directly" do
      assert Rules.eval(Rules.in_channel("C1"), msg(channel: "C1"), env())
    end
  end

  describe "parsing helpers" do
    test "parse_duration" do
      assert Rules.parse_duration("90s") == 90
      assert Rules.parse_duration("30m") == 1800
      assert Rules.parse_duration("2h") == 7200
      assert Rules.parse_duration("7d") == 604_800
      assert_raise ArgumentError, fn -> Rules.parse_duration("nope") end
    end

    test "parse_ts" do
      assert Rules.parse_ts("1700000000.000100") == {:ok, 1_700_000_000.0}
      assert Rules.parse_ts("1700000000") == {:ok, 1_700_000_000.0}
      assert Rules.parse_ts(" 1700000000.000100 ") == {:ok, 1_700_000_000.0}
      assert Rules.parse_ts(nil) == :error
      assert Rules.parse_ts("abc") == :error
    end

    test "parse_ts rejects malformed timestamps" do
      # Leading signs, junk suffixes and extra dots must not be coerced.
      assert Rules.parse_ts("1.2.3") == :error
      assert Rules.parse_ts("-1") == :error
      assert Rules.parse_ts("+5") == :error
      assert Rules.parse_ts("12abc") == :error
    end

    test "ts_to_unix converts a DateTime to unix seconds" do
      dt = DateTime.from_unix!(1_700_000_000)
      assert Predicate.ts_to_unix(dt) == 1_700_000_000
    end
  end

  describe "malformed rule args" do
    test "eval/3 stays boolean (returns false) for malformed predicate args" do
      assert Rules.eval(Rules.text_matches("foo"), msg(), env()) == false
      assert Rules.eval(Rules.thread_root_matches("foo"), msg(), env()) == false
      assert Rules.eval(Rules.is_thread_root(:yes), msg(), env()) == false
      assert Rules.eval(Rules.newer_than(nil), msg(), env()) == false
      assert Rules.eval(Rules.older_than(:bad), msg(), env()) == false
    end
  end
end
