defmodule SlackGoGoGo.Rules.CombinatorsTest do
  use ExUnit.Case

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules

  defp message do
    %Message{
      ts: "1700000000.000100",
      text: "hello",
      reactions: [%{name: "eyes", users: ["U1"], count: 1}]
    }
  end

  defp env, do: Rules.default_env()

  test "empty-list identities" do
    assert Rules.eval(Rules.all_of([]), message(), env()) == true
    assert Rules.eval(Rules.any_of([]), message(), env()) == false
    assert Rules.eval(Rules.none_of([]), message(), env()) == true
  end

  test "single-rule passthrough" do
    rule = Rules.has_reaction("eyes")

    assert Rules.eval(Rules.all_of([rule]), message(), env()) ==
             Rules.eval(rule, message(), env())

    assert Rules.eval(Rules.any_of([rule]), message(), env()) ==
             Rules.eval(rule, message(), env())
  end

  test "none_of([r]) is the negation of eval(r)" do
    rule = Rules.has_reaction("eyes")

    assert Rules.eval(Rules.none_of([rule]), message(), env()) ==
             not Rules.eval(rule, message(), env())
  end

  test "nesting of combinators" do
    rule =
      Rules.all_of([
        Rules.has_reaction("eyes"),
        Rules.any_of([Rules.text_matches(~r/hello/), Rules.text_matches(~r/xyz/)])
      ])

    assert Rules.eval(rule, message(), env())
  end
end
