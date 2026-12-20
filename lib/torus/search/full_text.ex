defmodule Torus.Search.FullText do
  @moduledoc false
  import Torus.Search.Common

  alias Torus.Search.Highlight

  @supported_weights ~w[A B C D]
  @term_functions ~w[websearch_to_tsquery plainto_tsquery phraseto_tsquery]a
  @rank_functions ~w[ts_rank_cd ts_rank]a
  @filter_types ~w[or concat none]a
  @true_false ~w[true false]a
  @order_types ~w[desc asc none]a

  def full_text(query, bindings, qualifiers, term, opts \\ []) do
    # Arguments fetching
    qualifiers = List.wrap(qualifiers)
    order = get_arg!(opts, :order, :desc, @order_types)
    options = parse_options(qualifiers, opts)
    filter_type = options.filter_type

    # Arguments preparation
    desc_asc =
      case parse_order(order) do
        "DESC" -> "DESC NULLS LAST"
        other -> other
      end

    concat_filter_fragment = concat_filter_fragment(qualifiers, term, options)
    order_fragment = rank_fragment(qualifiers, term, options, " #{desc_asc}")
    or_filter_ast = or_filter_ast(bindings, qualifiers, term, opts)

    # Query building
    query_ast =
      quote do
        unquote(query)
        |> apply_case(
          unquote(filter_type),
          fn
            :none, query ->
              query

            :or, query ->
              where(unquote(query), ^unquote(or_filter_ast))

            :concat, query ->
              where(unquote(query), [unquote_splicing(bindings)], unquote(concat_filter_fragment))
          end
        )
        |> apply_if(unquote(order) != :none, fn query ->
          order_by(query, [unquote_splicing(bindings)], unquote(order_fragment))
        end)
      end

    Highlight.merge_highlight(query_ast, bindings, term, opts, :word)
  end

  def branch(bindings, qualifiers, term, opts) do
    qualifiers = List.wrap(qualifiers)
    # An empty term matches every row with a constant rank, which inside RRF fusion
    # would boost `limit` arbitrary rows - so branches contribute no rows instead.
    opts = Keyword.put_new(opts, :empty_return, false)
    options = parse_options(qualifiers, opts)

    filters =
      case options.filter_type do
        :none ->
          # No user filter, but an empty term must still contribute no rows -
          # otherwise its constant rank boosts `limit` arbitrary rows in the fusion
          if options.empty_return do
            []
          else
            [non_empty_tsquery_filter(term, options)]
          end

        :or ->
          [or_filter_ast(bindings, qualifiers, term, opts)]

        :concat ->
          concat_fragment = concat_filter_fragment(qualifiers, term, options)

          [
            quote do
              dynamic([unquote_splicing(bindings)], unquote(concat_fragment))
            end
          ]
      end

    rank = rank_fragment(qualifiers, term, options, "")

    {filters, :desc, rank, []}
  end

  defp parse_options(qualifiers, opts) do
    language = get_language(opts)
    prefix_search = get_arg!(opts, :prefix_search, true, @true_false)
    empty_return = get_arg!(opts, :empty_return, true, @true_false)
    stored = get_arg!(opts, :stored, false, @true_false)
    term_function = get_arg!(opts, :term_function, :websearch_to_tsquery, @term_functions)
    rank_function = get_arg!(opts, :rank_function, :ts_rank_cd, @rank_functions)
    filter_type = get_arg!(opts, :filter_type, :or, @filter_types)

    rank_weights =
      Keyword.get_lazy(opts, :rank_weights, fn ->
        exceeding_size = max(length(qualifiers) - 4, 0)
        [:A, :B, :C, :D] ++ List.duplicate(:D, exceeding_size)
      end)

    rank_normalization =
      Keyword.get_lazy(opts, :rank_normalization, fn ->
        if rank_function == :ts_rank_cd, do: 4, else: 1
      end)

    coalesce = Keyword.get(opts, :coalesce, filter_type == :concat and length(qualifiers) > 1)
    coalesce = coalesce and filter_type == :concat and length(qualifiers) > 1

    raise_if(
      length(rank_weights) < length(qualifiers),
      "`rank_weights` should have at least as many weights as there are qualifiers."
    )

    raise_if(
      not Enum.all?(rank_weights, &(to_string(&1) in @supported_weights)),
      "Each rank weight from `rank_weights` should be one of the: #{@supported_weights}"
    )

    %{
      language: language,
      prefix_search: prefix_search,
      empty_return: empty_return,
      empty_return_sql: empty_return |> to_string() |> String.upcase(),
      term_function: term_function,
      rank_function: rank_function,
      filter_type: filter_type,
      rank_normalization: rank_normalization,
      prefix_string: prefix_search_string(prefix_search),
      weighted_columns: prepare_weights(qualifiers, stored, language, rank_weights, coalesce),
      rank_columns: rank_columns(qualifiers, stored, language, rank_weights)
    }
  end

  def to_tsquery(column, query_text, opts) do
    language = get_language(opts)
    prefix_search = get_arg!(opts, :prefix_search, true, @true_false)
    empty_return = get_arg!(opts, :empty_return, true, @true_false)
    stored = get_arg!(opts, :stored, false, @true_false)
    prefix_string = prefix_search_string(prefix_search)
    term_function = get_arg!(opts, :term_function, :websearch_to_tsquery, @term_functions)
    vector = if stored, do: "?", else: "to_tsvector(#{language}, ?)"
    empty_return = empty_return |> to_string() |> String.upcase()

    ts_vector_match_string =
      "#{vector} @@ (#{term_function}(#{language}, ?)#{prefix_string})::tsquery"

    if prefix_search do
      ts_vector_match_string = """
      CASE
          WHEN trim(#{term_function}(#{language}, ?)::text) = '' THEN #{empty_return}
          ELSE #{ts_vector_match_string}
      END
      """

      quote do
        fragment(
          unquote(ts_vector_match_string),
          unquote(query_text),
          unquote(column),
          unquote(query_text)
        )
      end
    else
      quote do
        fragment(
          unquote(ts_vector_match_string),
          unquote(column),
          unquote(query_text)
        )
      end
    end
  end

  defp non_empty_tsquery_filter(term, options) do
    %{language: language, term_function: term_function} = options
    non_empty_string = "trim(#{term_function}(#{language}, ?)::text) <> ''"

    quote do
      dynamic([], fragment(unquote(non_empty_string), ^unquote(term)))
    end
  end

  defp or_filter_ast(bindings, qualifiers, term, opts) do
    Enum.reduce(qualifiers, false, fn qualifier, conditions_acc ->
      quote do
        dynamic(
          [unquote_splicing(bindings)],
          to_tsquery(unquote(qualifier), ^unquote(term), unquote(opts)) or
            ^unquote(conditions_acc)
        )
      end
    end)
  end

  defp concat_filter_fragment(qualifiers, term, options) do
    %{
      language: language,
      prefix_search: prefix_search,
      empty_return_sql: empty_return_sql,
      term_function: term_function,
      prefix_string: prefix_string,
      weighted_columns: weighted_columns
    } = options

    concat_filter_string =
      "#{weighted_columns} @@ (#{term_function}(#{language}, ?)#{prefix_string})::tsquery"

    if prefix_search do
      # We need to handle empty strings for prefix search queries
      concat_filter_string = """
      CASE
          WHEN trim(#{term_function}(#{language}, ?)::text) = '' THEN #{empty_return_sql}
          ELSE #{concat_filter_string}
      END
      """

      quote do
        fragment(
          unquote(concat_filter_string),
          ^unquote(term),
          unquote_splicing(qualifiers),
          ^unquote(term)
        )
      end
    else
      quote do
        fragment(
          unquote(concat_filter_string),
          unquote_splicing(qualifiers),
          ^unquote(term)
        )
      end
    end
  end

  defp rank_fragment(qualifiers, term, options, suffix) do
    %{
      language: language,
      prefix_search: prefix_search,
      term_function: term_function,
      rank_function: rank_function,
      rank_normalization: rank_normalization,
      prefix_string: prefix_string,
      rank_columns: rank_columns
    } = options

    order_string =
      "#{rank_function}(#{rank_columns}, (#{term_function}(#{language}, ?)#{prefix_string})::tsquery, #{rank_normalization})"

    if prefix_search do
      # We need to handle empty strings for prefix search queries
      order_string = """
      (CASE
          WHEN trim(#{term_function}(#{language}, ?)::text) = '' THEN 1
          ELSE #{order_string}
      END)#{suffix}
      """

      quote do
        fragment(
          unquote(order_string),
          ^unquote(term),
          unquote_splicing(qualifiers),
          ^unquote(term)
        )
      end
    else
      order_string = "#{order_string}#{suffix}"

      quote do
        fragment(unquote(order_string), unquote_splicing(qualifiers), ^unquote(term))
      end
    end
  end

  defp prepare_weights(qualifiers, false, language, rank_weights, coalesce) do
    qualifiers
    |> Enum.with_index()
    |> Enum.map_join(" || ", fn {_qualifier, index} ->
      weight = Enum.fetch!(rank_weights, index)
      coalesce = if coalesce, do: "COALESCE(?, '')", else: "?"
      "setweight(to_tsvector(#{language}, #{coalesce}), '#{weight}')"
    end)
  end

  defp prepare_weights(qualifiers, true, _language, rank_weights, coalesce) do
    qualifiers
    |> Enum.with_index()
    |> Enum.map_join(" || ", fn {_qualifier, index} ->
      weight = Enum.fetch!(rank_weights, index)
      coalesce = if coalesce, do: "COALESCE(?, '')", else: "?"
      "setweight(#{coalesce}, '#{weight}')"
    end)
  end

  # `||` with one NULL column makes the whole rank NULL, so a row that matches in
  # another column would sort below every other match. The COALESCE goes around the
  # tsvector, so columns of other types, such as jsonb, still work.
  defp rank_columns([_qualifier] = qualifiers, stored, language, rank_weights) do
    prepare_weights(qualifiers, stored, language, rank_weights, false)
  end

  defp rank_columns(qualifiers, stored, language, rank_weights) do
    vector = if stored, do: "?", else: "to_tsvector(#{language}, ?)"

    qualifiers
    |> Enum.with_index()
    |> Enum.map_join(" || ", fn {_qualifier, index} ->
      "setweight(COALESCE(#{vector}, ''), '#{Enum.fetch!(rank_weights, index)}')"
    end)
  end

  defp prefix_search_string(prefix_search) when is_boolean(prefix_search) do
    if prefix_search, do: "::text || ':*'", else: ""
  end
end
