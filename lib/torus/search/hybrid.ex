defmodule Torus.Search.Hybrid do
  @moduledoc false
  import Torus.Search.Common
  import Ecto.Query, warn: false

  alias Torus.Search.Highlight
  alias Torus.Search.Hybrid

  @search_modules %{
    full_text: Torus.Search.FullText,
    similarity: Torus.Search.Similarity,
    semantic: Torus.Search.Semantic,
    bm25: Torus.Search.BM25
  }

  @branch_types Map.keys(@search_modules)
  @index_ordered_types ~w(semantic bm25)a

  @unsupported_branch_options [
    order: "branches are always ranked best-first",
    score_key: "the fused score is exposed by `hybrid/4` itself",
    distance_key: "the fused score is exposed by `hybrid/4` itself"
  ]

  def hybrid(query, bindings, searches, opts) do
    opts = unpin_options(opts)
    k = Keyword.get(opts, :k, 60)
    final_limit = Keyword.get(opts, :limit, :none)
    score_key = Keyword.get(opts, :score_key, :none)
    primary_key = Keyword.get(opts, :primary_key, nil)
    source = List.first(bindings)

    validate_score_key!(score_key)
    validate_k!(k)

    if final_limit != :none do
      validate_limit!(final_limit, "The `limit` option")
    end

    raise_if(
      not (is_list(searches) and searches != [] and
             Enum.all?(searches, &match?({type, _spec} when type in @branch_types, &1))),
      """
      Torus.hybrid/4 expects a compile-time keyword list of search branches, \
      with keys among: #{inspect(@branch_types)}. For example:

          Torus.hybrid(query, [p], [
            full_text: {[p.title, p.body], term},
            semantic: {p.embedding, vector}
          ])
      """
    )

    branches = for {type, spec} <- searches, do: build_branch(type, spec, bindings)

    preludes = Enum.flat_map(branches, & &1.preludes)

    wrapped_branches =
      for branch <- branches do
        sorted_rows = sorted_rows_ast(branch, bindings, source)

        if branch.rank_before_limit,
          do: rank_then_limit_ast(sorted_rows, branch),
          else: limit_then_rank_ast(sorted_rows, branch)
      end

    unioned =
      Enum.reduce(tl(wrapped_branches), hd(wrapped_branches), fn wrapped, acc ->
        quote do
          union_all(unquote(acc), ^unquote(wrapped))
        end
      end)

    fused =
      quote do
        from(union_row in subquery(unquote(unioned)),
          group_by: union_row.id,
          select: %{
            id: union_row.id,
            score:
              sum(
                fragment(
                  "? * (1.0 / (? + ?))",
                  union_row.weight,
                  ^unquote(k),
                  union_row.rank
                )
              )
          }
        )
      end

    final =
      quote do
        unquote_splicing(preludes)

        torus_hybrid_source_query =
          unquote(query)
          |> Ecto.Queryable.to_query()
          |> Ecto.Query.exclude(:order_by)

        torus_hybrid_primary_key =
          Hybrid.primary_key!(torus_hybrid_source_query, unquote(primary_key))

        torus_hybrid_branch_base =
          torus_hybrid_source_query
          |> Ecto.Query.exclude(:select)
          |> Ecto.Query.exclude(:preload)
          |> Ecto.Query.exclude(:limit)
          |> Ecto.Query.exclude(:offset)

        torus_hybrid_source_query
        |> join(:inner, [unquote_splicing(bindings)], fused_row in subquery(unquote(fused)),
          on: field(unquote(source), ^torus_hybrid_primary_key) == fused_row.id,
          as: :torus_hybrid
        )
        |> order_by([unquote_splicing(bindings), torus_hybrid: fused_row], [
          {:desc, fused_row.score},
          {:asc, field(unquote(source), ^torus_hybrid_primary_key)}
        ])
      end

    final =
      if final_limit == :none do
        final
      else
        quote do
          unquote(final) |> limit(^unquote(final_limit))
        end
      end

    final =
      if score_key == :none do
        final
      else
        quote do
          unquote(final)
          |> select_merge([unquote_splicing(bindings), torus_hybrid: fused_row], %{
            unquote(score_key) => fused_row.score
          })
        end
      end

    Enum.reduce(branches, final, fn
      %{highlight: nil}, final_acc ->
        final_acc

      %{highlight: %{term: term, opts: opts}}, final_acc ->
        Highlight.merge_highlight(final_acc, bindings, term, opts, :word)
    end)
  end

  def primary_key!(_query, primary_key) when is_atom(primary_key) and not is_nil(primary_key) do
    primary_key
  end

  def primary_key!(%Ecto.Query{from: %{source: {_table, schema}}}, nil) when not is_nil(schema) do
    case schema.__schema__(:primary_key) do
      [primary_key] ->
        primary_key

      other ->
        raise ArgumentError, """
        Torus.hybrid/4 requires a single-column primary key, got: #{inspect(other)}.
        Pass the `:primary_key` option to choose the column to fuse on.
        """
    end
  end

  def primary_key!(%Ecto.Query{}, nil) do
    raise ArgumentError, """
    Torus.hybrid/4 can't detect the primary key of a schemaless query.
    Pass the `:primary_key` option to choose the column to fuse on.
    """
  end

  defp build_branch(type, spec, bindings) do
    module = Map.fetch!(@search_modules, type)
    {qualifiers, term, branch_opts} = parse_spec(type, spec)
    {weight, branch_opts} = Keyword.pop(branch_opts, :weight, 1.0)
    {branch_limit, branch_opts} = Keyword.pop(branch_opts, :limit, 20)
    {highlight, branch_opts} = Keyword.pop(branch_opts, :highlight)

    raise_if(
      not is_boolean(Keyword.get(branch_opts, :exact, true)),
      "The `exact` option of a hybrid branch must be `true` or `false`."
    )

    {exact, branch_opts} = Keyword.pop(branch_opts, :exact)
    rank_before_limit = is_nil(exact) and filtered_bm25?(type, branch_opts)

    for {option, explanation} <- @unsupported_branch_options do
      raise_if(
        Keyword.has_key?(branch_opts, option),
        "The `#{option}` option is not supported in hybrid branches - #{explanation}."
      )
    end

    raise_if(
      highlight != nil and type == :semantic,
      "The `highlight` option is not supported in `semantic` branches - " <>
        "semantic matches aren't lexical, so there is nothing to highlight."
    )

    validate_weight!(weight)
    validate_limit!(branch_limit, "The `limit` of a hybrid branch")

    {filters, direction, rank, preludes} = module.branch(bindings, qualifiers, term, branch_opts)

    # Ordered index scans (HNSW, IVFFlat, BM25) apply `where` filters after they stop
    # reading, so a filtered branch can come back short. `+ 0` keeps Postgres from
    # matching the sort to such an index.
    rank =
      if exact == false or rank_before_limit,
        do: rank,
        else: quote(do: fragment("(?) + 0", unquote(rank)))

    %{
      filters: filters,
      direction: if(direction == :desc, do: :desc_nulls_last, else: direction),
      rank: rank,
      preludes: preludes,
      weight: weight,
      limit: branch_limit,
      # Before Postgres 17, an ordered index scan has to supply every sort key, so an
      # `exact: false` branch can't also break ties by primary key.
      break_ties: exact != false or type not in @index_ordered_types,
      rank_before_limit: rank_before_limit,
      highlight: highlight && %{term: term, opts: Keyword.put(branch_opts, :highlight, highlight)}
    }
  end

  defp filtered_bm25?(type, branch_opts) do
    type == :bm25 and
      (Keyword.get(branch_opts, :pre_filter) == true or
         Keyword.get(branch_opts, :score_threshold) != nil)
  end

  # The limit must apply before `row_number()`: a window function reads every row it
  # ranks, so ranking first would stop Postgres from using a top-k index scan.
  defp limit_then_rank_ast(sorted_rows, branch) do
    quote do
      from(top_row in subquery(unquote(sorted_rows) |> limit(^unquote(branch.limit))),
        select: %{
          id: top_row.id,
          rank:
            over(row_number(),
              order_by: [{unquote(branch.direction), top_row.sort_value}, {:asc, top_row.id}]
            ),
          weight: type(^unquote(branch.weight), :float)
        }
      )
    end
  end

  # pg_textsearch 0.5 stops an index scan at the query's limit, before Postgres applies
  # the `where` filters. Ranking first hides the limit from it, so the scan returns up to
  # `pg_textsearch.default_limit` rows for the filters to pick from.
  defp rank_then_limit_ast(sorted_rows, branch) do
    quote do
      from(
        ranked_row in subquery(
          from(sorted_row in subquery(unquote(sorted_rows)),
            select: %{
              id: sorted_row.id,
              rank:
                selected_as(
                  over(row_number(),
                    order_by: [
                      {unquote(branch.direction), sorted_row.sort_value},
                      {:asc, sorted_row.id}
                    ]
                  ),
                  :rank
                )
            },
            order_by: selected_as(:rank),
            limit: ^unquote(branch.limit)
          )
        ),
        select: %{
          id: ranked_row.id,
          rank: ranked_row.rank,
          weight: type(^unquote(branch.weight), :float)
        }
      )
    end
  end

  defp sorted_rows_ast(branch, bindings, source) do
    filtered =
      Enum.reduce(branch.filters, quote(do: torus_hybrid_branch_base), fn filter, acc ->
        quote do
          where(unquote(acc), ^unquote(filter))
        end
      end)

    tie_break =
      if branch.break_ties,
        do: [quote(do: {:asc, field(unquote(source), ^torus_hybrid_primary_key)})],
        else: []

    quote do
      unquote(filtered)
      |> select([unquote_splicing(bindings)], %{
        id: field(unquote(source), ^torus_hybrid_primary_key),
        sort_value: selected_as(unquote(branch.rank), :sort_value)
      })
      |> order_by([unquote_splicing(bindings)], [
        {unquote(branch.direction), selected_as(:sort_value)},
        unquote_splicing(tie_break)
      ])
    end
  end

  defp validate_score_key!(score_key) do
    raise_if(
      is_nil(score_key) or not is_atom(score_key),
      "The `score_key` option must be a non-nil atom."
    )
  end

  defp validate_k!(k) do
    k = literal_number(k)

    raise_if(
      is_binary(k) or is_atom(k) or is_list(k) or (is_number(k) and k <= 0),
      "The `k` option must be a positive number."
    )
  end

  defp validate_weight!(weight) do
    weight = literal_number(weight)

    raise_if(
      is_binary(weight) or is_atom(weight) or is_list(weight) or
        (is_number(weight) and weight < 0),
      "The `weight` of a hybrid branch must be a non-negative number."
    )
  end

  defp validate_limit!(limit, description) do
    limit = literal_number(limit)

    raise_if(
      is_binary(limit) or is_atom(limit) or is_list(limit) or
        is_float(limit) or (is_integer(limit) and limit <= 0),
      "#{description} must be a positive integer."
    )
  end

  # Negative literals appear in the AST as a unary minus, e.g. `-1.0` is
  # `{:-, _meta, [1.0]}` - normalize them so literal validations catch them.
  defp literal_number({:-, _meta, [number]}) when is_number(number), do: -number
  defp literal_number(other), do: other

  defp parse_spec(_type, {qualifiers, term}), do: {qualifiers, unpin(term), []}

  defp parse_spec(type, {:{}, _meta, [qualifiers, term, branch_opts]}) do
    raise_if(
      not Keyword.keyword?(branch_opts),
      "The options of the `#{type}` hybrid branch must be a compile-time keyword list."
    )

    {qualifiers, unpin(term), unpin_options(branch_opts)}
  end

  defp parse_spec(type, _spec) do
    raise "The `#{type}` hybrid branch must be a `{qualifiers, term}` or " <>
            "`{qualifiers, term, opts}` tuple."
  end
end
