defmodule SlackGoGoGo.Rules.PropertyTest do
  use ExUnit.Case
  use ExUnitProperties

  alias SlackGoGoGo.Message
  alias SlackGoGoGo.Rules

  defp gen_message do
    tuple({
      member_of(["hello", "foo bar", "migration", "", nil]),
      member_of(["U1", "U2", "U3", nil]),
      member_of(["1700000000.000100", "1700000100.000200", nil]),
      member_of([nil, "1700000000.000100", "1700000100.000200"]),
      member_of(["C1", "C2", nil]),
      one_of([constant(nil), list_of(member_of(["eyes", "done", "heart"]), max_length: 3)])
    })
    |> map(fn {text, user, ts, thread_ts, channel, reactions} ->
      %Message{
        text: text,
        user: user,
        ts: ts,
        thread_ts: thread_ts,
        channel: channel,
        reactions:
          if is_list(reactions) do
            Enum.map(reactions, &%{name: &1, users: ["U1"], count: 1})
          else
            nil
          end
      }
    end)
  end

  defp gen_env do
    one_of([
      constant(%{
        me: "U1",
        now: DateTime.from_unix!(1_700_000_000),
        thread_roots: %{},
        channels: %{"#general" => "C1"}
      }),
      constant(Rules.default_env()),
      constant(%{}),
      constant(%{now: DateTime.from_unix!(1_700_000_000), channels: %{"#general" => "C1"}})
    ])
  end

  defp gen_leaf do
    one_of([
      constant(Rules.has_reaction("eyes")),
      constant(Rules.has_reaction("done")),
      constant(Rules.missing_reaction("done")),
      constant(Rules.text_matches(~r/foo/)),
      constant(Rules.text_matches(~r/bar/)),
      constant(Rules.thread_root_matches(~r/foo/)),
      constant(Rules.author_is("U1")),
      constant(Rules.author_is("U2")),
      constant(Rules.is_thread_root(true)),
      constant(Rules.is_thread_root(false)),
      constant(Rules.newer_than("30m")),
      constant(Rules.older_than("30m")),
      constant(Rules.in_channel("C1")),
      constant(Rules.in_channel("#general"))
    ])
  end

  defp gen_leaf_list, do: list_of(gen_leaf(), max_length: 3)

  defp gen_rule do
    one_of([
      gen_leaf(),
      map(gen_leaf_list(), &Rules.all_of/1),
      map(gen_leaf_list(), &Rules.any_of/1),
      map(gen_leaf_list(), &Rules.none_of/1)
    ])
  end

  property "eval/3 is total and always returns a boolean" do
    check all(rule <- gen_rule(), message <- gen_message(), env <- gen_env()) do
      assert is_boolean(Rules.eval(rule, message, env))
    end
  end

  property "empty combinator identities hold" do
    check all(message <- gen_message(), env <- gen_env()) do
      assert Rules.eval(Rules.all_of([]), message, env) == true
      assert Rules.eval(Rules.any_of([]), message, env) == false
      assert Rules.eval(Rules.none_of([]), message, env) == true
    end
  end

  property "none_of([r]) equals the negation of eval(r)" do
    check all(rule <- gen_leaf(), message <- gen_message(), env <- gen_env()) do
      assert Rules.eval(Rules.none_of([rule]), message, env) ==
               not Rules.eval(rule, message, env)
    end
  end

  property "De Morgan: any(rs) == not all(none_of each)" do
    check all(rules <- gen_leaf_list(), message <- gen_message(), env <- gen_env()) do
      lhs = Rules.eval(Rules.any_of(rules), message, env)
      rhs = not Rules.eval(Rules.all_of(Enum.map(rules, &Rules.none_of([&1]))), message, env)
      assert lhs == rhs
    end
  end

  property "all_of and any_of are order-independent" do
    check all(rules <- gen_leaf_list(), message <- gen_message(), env <- gen_env()) do
      assert Rules.eval(Rules.all_of(rules), message, env) ==
               Rules.eval(Rules.all_of(Enum.reverse(rules)), message, env)

      assert Rules.eval(Rules.any_of(rules), message, env) ==
               Rules.eval(Rules.any_of(Enum.reverse(rules)), message, env)
    end
  end
end
