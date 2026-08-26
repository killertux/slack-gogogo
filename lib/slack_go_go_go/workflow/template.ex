defmodule SlackGoGoGo.Workflow.Template do
  @moduledoc """
  Run-time `{{ ... }}` placeholder resolution against a live `%Context{}`.

  Step options can carry templates that are resolved per-run, once the prior steps
  have populated `context.results` / `context.vars`. Supported forms:

    * `{{ count }}` — `ctx.results[:count]`, else `ctx.vars[:count]`, else `""`.
    * `{{ results.foo }}` — `get_in(ctx.results, [:foo])`.
    * `{{ vars.bar }}` — `get_in(ctx.vars, [:bar])`.

  Whitespace inside the braces is trimmed; multiple placeholders per string are
  supported. Values become strings via `to_string/1` when `String.Chars` is
  implemented (e.g. integers, strings), otherwise `inspect/1` — so a `{{ messages }}`
  that resolves to a list still renders rather than raising.

  `resolve_options/2` walks an option map and resolves *string leaves only*: it
  recurses into plain maps, keyword lists and lists but leaves structs
  (`%Rule{}`, `%Regex{}`, `%Message{}`) and non-string values untouched.
  """

  alias SlackGoGoGo.Workflow.Context

  @placeholder ~r/\{\{\s*(.*?)\s*\}\}/

  @doc "Resolves every `{{ ... }}` placeholder in `string` against the context."
  @spec resolve(String.t(), Context.t()) :: String.t()
  def resolve(string, %Context{} = ctx) when is_binary(string) do
    Regex.replace(@placeholder, string, fn _full, expr ->
      lookup(expr, ctx) |> stringify()
    end)
  end

  @doc """
  Resolves string leaves in an option structure against the context.

  Recurses into maps, keyword lists and lists; structs and non-string values pass
  through untouched. Returns a structure of the same shape as the input.
  """
  @spec resolve_options(map(), Context.t()) :: map()
  def resolve_options(options, %Context{} = ctx), do: walk(options, ctx)

  # -- resolution ------------------------------------------------------------

  defp lookup("count", ctx) do
    case Map.fetch(ctx.results, :count) do
      {:ok, value} ->
        value

      :error ->
        case Map.fetch(ctx.vars, :count) do
          {:ok, value} -> value
          :error -> ""
        end
    end
  end

  defp lookup(expr, ctx) do
    case String.split(expr, ".") do
      ["results" | segments] -> resolve_path(ctx.results, segments)
      ["vars" | segments] -> resolve_path(ctx.vars, segments)
      _ -> ""
    end
  end

  defp resolve_path(container, segments) do
    with {:ok, keys} <- segments_to_keys(segments),
         {:ok, value} <- walk_path(container, keys) do
      value
    else
      # A missing key or a path into a struct yields the empty string.
      _ -> ""
    end
  end

  # Results/vars are keyed by atoms. Resolve a segment to an *existing* atom (never
  # create one, so a typo can't grow the atom table), treating a missing atom as a
  # missing key.
  defp segments_to_keys(segments) do
    segments
    |> Enum.reduce_while({:ok, []}, fn segment, {:ok, acc} ->
      case existing_atom(segment) do
        {:ok, key} -> {:cont, {:ok, [key | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, keys} -> {:ok, Enum.reverse(keys)}
      :error -> :error
    end
  end

  defp existing_atom(segment) do
    {:ok, String.to_existing_atom(segment)}
  rescue
    ArgumentError -> :error
  end

  # Walk a path, distinguishing a present value (even `false`/`nil`) from a missing
  # key. Only plain maps are traversed; structs and scalars at a segment are leaves.
  defp walk_path(value, []), do: {:ok, value}

  defp walk_path(map, [key | rest]) when is_map(map) and not is_struct(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> walk_path(value, rest)
      :error -> :error
    end
  end

  defp walk_path(_other, [_key | _rest]), do: :error

  # -- stringification -------------------------------------------------------

  defp stringify(value) do
    to_string(value)
  rescue
    _ -> inspect(value)
  end

  # -- option walking --------------------------------------------------------

  defp walk(%{} = map, ctx) when not is_struct(map) do
    Map.new(map, fn {key, value} -> {walk_key(key, ctx), walk(value, ctx)} end)
  end

  defp walk(list, ctx) when is_list(list) do
    if Keyword.keyword?(list) do
      Enum.map(list, fn {key, value} -> {walk_key(key, ctx), walk(value, ctx)} end)
    else
      Enum.map(list, &walk(&1, ctx))
    end
  end

  defp walk(string, ctx) when is_binary(string), do: resolve(string, ctx)

  defp walk(other, _ctx), do: other

  # Option keys are configuration identifiers, never templates — leave them as-is.
  defp walk_key(key, _ctx), do: key
end
