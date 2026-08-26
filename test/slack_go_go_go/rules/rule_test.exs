defmodule SlackGoGoGo.Rules.RuleTest do
  use ExUnit.Case

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules

  defp msg(overrides \\ []) do
    base = [
      ts: "1700000000.000100",
      user: "U1",
      text: "hi",
      thread_ts: nil,
      channel: "C1",
      reactions: []
    ]

    struct(Message, Keyword.merge(base, overrides))
  end

  defp env(overrides \\ []) do
    Rules.default_env() |> Map.merge(Enum.into(overrides, %{}))
  end

  test "eval/3 dispatches a leaf predicate" do
    eyed = msg(reactions: [%{name: "eyes", users: ["U1"], count: 1}])
    assert Rules.eval(Rules.has_reaction("eyes"), eyed, env())
    refute Rules.eval(Rules.has_reaction("eyes"), msg(), env())
  end

  test "eval/3 handles nested all_of(any_of(...))" do
    rule =
      Rules.all_of([
        Rules.author_is("U1"),
        Rules.any_of([
          Rules.text_matches(~r/hello/),
          Rules.in_channel("C9")
        ])
      ])

    assert Rules.eval(rule, msg(user: "U1", text: "hello world", channel: "C1"), env())
    refute Rules.eval(rule, msg(user: "U2", text: "hello world", channel: "C1"), env())
  end

  describe "the two article scenarios" do
    test "scenario 1: has_reaction(:eyes:)" do
      rule = Rules.has_reaction("eyes")

      assert Rules.eval(rule, msg(reactions: [%{name: "eyes", users: ["U1"], count: 1}]), env())
      refute Rules.eval(rule, msg(reactions: [%{name: "done", users: ["U1"], count: 1}]), env())
    end

    test "scenario 2: thread root matches /migration/i AND missing :done:" do
      root = %Message{
        ts: "1700000000.000100",
        text: "Migration to new infra is on",
        thread_ts: nil
      }

      rule =
        Rules.all_of([
          Rules.thread_root_matches(~r/migration/i),
          Rules.missing_reaction("done")
        ])

      e = env(thread_roots: %{"1700000000.000100" => root})

      reply =
        msg(ts: "1700000001.000100", thread_ts: "1700000000.000100", text: "reply", reactions: [])

      assert Rules.eval(rule, reply, e)

      reply_done = %{reply | reactions: [%{name: "done", users: ["U1"], count: 1}]}
      refute Rules.eval(rule, reply_done, e)
    end
  end
end
