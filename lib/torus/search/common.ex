defmodule Torus.Search.Common do
  @moduledoc false

  @order_types ~w[asc desc none]a
  @default_language "english"

  def raise_if(condition, message) do
    if condition, do: raise(message)
  end

  def get_language(opts) do
    opts |> Keyword.get(:language, @default_language) |> then(&("'" <> &1 <> "'"))
  end

  def get_arg!(opts, value_key, value_default, supported_values) do
    value = Keyword.get(opts, value_key, value_default)

    raise_if(
      value not in supported_values,
      "The value of `#{value_key}` should be one of the: #{inspect(supported_values)}"
    )

    value
  end

  def parse_order(order) when order in @order_types do
    order |> to_string() |> String.upcase()
  end

  # The macros bind terms and runtime options as query parameters themselves, so a
  # caller's `^` (natural inside Ecto queries) is stripped instead of rejected.
  def unpin({:^, _meta, [value]}), do: value
  def unpin(value), do: value

  def unpin_options(opts) do
    if Keyword.keyword?(opts), do: for({key, value} <- opts, do: {key, unpin(value)}), else: opts
  end

  @doc false
  def apply_if(query, condition, query_fun) do
    if condition, do: query_fun.(query), else: query
  end

  # An empty term degenerates ranking (every row ties), which inside RRF fusion
  # would boost arbitrary rows - hybrid branches filter it out with this.
  def non_empty_term_filter(term) do
    quote do
      dynamic([], fragment("trim(?) <> ''", ^unquote(term)))
    end
  end

  # A row whose searched columns are all NULL has nothing to compare, so hybrid
  # branches filter it out instead of ranking it with a NULL or zero score.
  def any_present_filter(bindings, qualifiers) do
    # Without this, the quoted `dynamic` would need the caller to import it
    import Ecto.Query, only: [dynamic: 2], warn: false

    any_present =
      qualifiers
      |> List.wrap()
      |> Enum.map(fn qualifier -> quote do: not is_nil(unquote(qualifier)) end)
      |> Enum.reduce(fn present, any_present ->
        quote do: unquote(any_present) or unquote(present)
      end)

    quote do
      dynamic([unquote_splicing(bindings)], unquote(any_present))
    end
  end

  @doc false
  def apply_case(query, case_condition, query_fun) do
    query_fun.(case_condition, query)
  end
end
