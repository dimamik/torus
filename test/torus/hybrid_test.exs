defmodule Torus.HybridTest do
  @moduledoc false
  use Torus.Case, async: true

  import Ecto.Query

  defp rrf(rank, k \\ 60, weight \\ 1.0), do: weight * (1.0 / (k + rank))

  describe "hybrid/4 - partial embedding coverage" do
    setup do
      vector = Pgvector.new([1.0, 0.0, 0.0])
      insert_post!(title: "near", embedding: vector)
      insert_post!(title: "far", embedding: Pgvector.new([0.0, 0.0, 1.0]))
      insert_post!(title: "wand")
      for index <- 1..7, do: insert_post!(title: "filler #{index}")

      %{vector: vector}
    end

    test "a missing embedding contributes no semantic rank", %{vector: vector} do
      scores =
        Post
        |> Torus.hybrid([p],
          full_text: {p.title, "wand"},
          semantic: {p.embedding, vector, limit: 10}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()
        |> Map.new()

      assert_in_delta scores["wand"], rrf(1), 1.0e-12
      assert map_size(scores) == 3
      assert_in_delta scores["near"], rrf(1), 1.0e-12
      assert_in_delta scores["far"], rrf(2), 1.0e-12
    end

    test "semantic pre_filter takes a runtime cutoff", %{vector: vector} do
      search = fn cutoff ->
        Post
        |> Torus.hybrid([p],
          semantic: {p.embedding, vector, distance: :cosine_distance, pre_filter: cutoff}
        )
        |> select([p], p.title)
        |> Repo.all()
      end

      assert search.(1.5) == ["near", "far"]
      assert search.(1.0) == ["near"]
      assert search.(1) == ["near"]
      assert_raise RuntimeError, ~r/must be a number, got: nil/, fn -> search.(nil) end
    end

    test "semantic pre_filter accepts a pinned cutoff", %{vector: vector} do
      search = fn cutoff ->
        Post
        |> Torus.hybrid([p],
          semantic: {p.embedding, vector, distance: :cosine_distance, pre_filter: ^cutoff}
        )
        |> select([p], p.title)
        |> Repo.all()
      end

      assert search.(1.5) == ["near", "far"]
      assert search.(1.0) == ["near"]
      assert_raise RuntimeError, ~r/must be a number, got: nil/, fn -> search.(nil) end
    end
  end

  describe "hybrid/4 - fusion" do
    setup do
      insert_post!(title: "hogwarts wand", body: "A wand chooses the wizard.")
      insert_post!(title: "hogwart", body: "Almost the school.")
      insert_post!(title: "owl post", body: "Mail delivery by owls.")

      :ok
    end

    test "fuses ranks with hand-computed RRF scores" do
      results =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], "wand"},
          similarity: {[p.title], "hogwarts"}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      assert [{"hogwarts wand", first}, {"hogwart", second}, {"owl post", third}] = results

      # "hogwarts wand" is rank 1 in both branches, the others match similarity only
      assert_in_delta first, rrf(1) + rrf(1), 1.0e-12
      assert_in_delta second, rrf(2), 1.0e-12
      assert_in_delta third, rrf(3), 1.0e-12
    end

    test "weights scale branch contributions" do
      results =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], "wand", weight: 2.0},
          similarity: {[p.title], "hogwarts", weight: 0.5}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      assert [{"hogwarts wand", first} | _rest] = results
      assert_in_delta first, rrf(1, 60, 2.0) + rrf(1, 60, 0.5), 1.0e-12
    end

    test "the same branch type can appear more than once" do
      results =
        Post
        |> Torus.hybrid([p],
          similarity: {[p.title], "hogwarts", weight: 2.0},
          similarity: {[p.body], "wand", weight: 0.5}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      assert [{"hogwarts wand", first}, _second, _third] = results
      assert_in_delta first, rrf(1, 60, 2.0) + rrf(1, 60, 0.5), 1.0e-12
    end

    test "an empty full_text term contributes no rows to the fusion" do
      results =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], ""},
          similarity: {[p.title], "hogwarts"}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      # Only the similarity branch contributes - full_text adds nothing for an empty term
      assert [{"hogwarts wand", first}, {"hogwart", second}, {"owl post", third}] = results
      assert_in_delta first, rrf(1), 1.0e-12
      assert_in_delta second, rrf(2), 1.0e-12
      assert_in_delta third, rrf(3), 1.0e-12
    end

    test "an empty full_text term contributes no rows even with filter_type: :none" do
      results =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], "", filter_type: :none},
          similarity: {[p.title], "hogwarts"}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      # Only the similarity branch contributes despite the unfiltered full_text branch
      assert [{"hogwarts wand", first}, {"hogwart", second}, {"owl post", third}] = results
      assert_in_delta first, rrf(1), 1.0e-12
      assert_in_delta second, rrf(2), 1.0e-12
      assert_in_delta third, rrf(3), 1.0e-12
    end

    test "an empty similarity term contributes no rows to the fusion" do
      results =
        Post
        |> Torus.hybrid([p],
          similarity: {[p.title], ""},
          full_text: {[p.title, p.body], "wand"}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      # Only the full_text branch contributes - the empty similarity term would
      # otherwise rank every row with a constant 0 similarity
      assert [{"hogwarts wand", first}] = results
      assert_in_delta first, rrf(1), 1.0e-12
    end

    test "empty_return: true lets an empty full_text term contribute all rows" do
      results =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], "", filter_type: :none, empty_return: true}
        )
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      assert length(results) == 3
    end

    test "full_text branch supports filter_type: :concat" do
      results =
        Post
        |> Torus.hybrid([p], full_text: {[p.title, p.body], "wand", filter_type: :concat})
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwarts wand"] = results
    end

    test "bm25 branch generates a ranked <@> subquery" do
      sql =
        Post
        |> Torus.hybrid([p], bm25: {p.body, "search"})
        |> QueryInspector.substituted_sql()

      assert sql =~ "row_number()"
      assert sql =~ ~s|<@> 'search'|
      # An empty term must contribute no rows to the fusion
      assert sql =~ ~s|trim('search') <> ''|
      assert sql =~ ~r/NOT \(\w+\."body" IS NULL\)/
    end

    test "semantic branch pre_filter excludes distant rows" do
      Repo.update_all(where(Post, title: "hogwarts wand"),
        set: [embedding: Pgvector.new([1.0, 0.0, 0.0])]
      )

      Repo.update_all(where(Post, title: "hogwart"),
        set: [embedding: Pgvector.new([0.9, 0.1, 0.0])]
      )

      Repo.update_all(where(Post, title: "owl post"),
        set: [embedding: Pgvector.new([0.0, 0.0, 1.0])]
      )

      search_vector = Pgvector.new([1.0, 0.0, 0.0])

      results =
        Post
        |> Torus.hybrid([p],
          semantic: {p.embedding, search_vector, distance: :cosine_distance, pre_filter: 0.5}
        )
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwarts wand", "hogwart"] = results
    end

    test ":primary_key fuses schemaless queries" do
      results =
        from(p in "posts")
        |> Torus.hybrid([p], [similarity: {[p.title], "hogwarts"}], primary_key: :id)
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwarts wand", "hogwart", "owl post"] = results
    end

    test "custom k changes the smoothing" do
      results =
        Post
        |> Torus.hybrid([p], [similarity: {[p.title], "hogwarts"}], k: 1)
        |> select([p, torus_hybrid: fused], {p.title, fused.score})
        |> Repo.all()

      assert [{"hogwarts wand", first} | _rest] = results
      assert_in_delta first, rrf(1, 1), 1.0e-12
    end

    test "semantic branch fuses with keyword branches" do
      Repo.update_all(where(Post, title: "hogwarts wand"),
        set: [embedding: Pgvector.new([1.0, 0.0, 0.0])]
      )

      Repo.update_all(where(Post, title: "hogwart"),
        set: [embedding: Pgvector.new([0.9, 0.1, 0.0])]
      )

      Repo.update_all(where(Post, title: "owl post"),
        set: [embedding: Pgvector.new([0.0, 0.0, 1.0])]
      )

      search_vector = Pgvector.new([1.0, 0.0, 0.0])

      results =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], "wand"},
          similarity: {[p.title], "hogwarts"},
          semantic: {p.embedding, search_vector, distance: :cosine_distance}
        )
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwarts wand", "hogwart", "owl post"] = results
    end

    test "discards order_by piped in before the fusion" do
      results =
        Post
        |> order_by([p], desc: p.title)
        |> Torus.hybrid([p], similarity: {[p.title], "hogwarts"})
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwarts wand", "hogwart", "owl post"] = results
    end

    test "preload piped in before the fusion applies to the result" do
      author = insert_author!(name: "Rita Skeeter")
      Repo.update_all(Post, set: [author_id: author.id])

      results =
        Post
        |> preload(:author)
        |> Torus.hybrid([p], similarity: {[p.title], "hogwarts"})
        |> Repo.all()

      assert [%Post{title: "hogwarts wand", author: %Author{name: "Rita Skeeter"}} | _rest] =
               results
    end

    test "offset piped in before the fusion skips fused rows, not branch rows" do
      results =
        Post
        |> offset(1)
        |> Torus.hybrid([p], similarity: {[p.title], "hogwarts"})
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwart", "owl post"] = results
    end

    test "base query filters apply to every branch" do
      results =
        Post
        |> where([p], p.title != "hogwarts wand")
        |> Torus.hybrid([p], similarity: {[p.title], "hogwarts"})
        |> select([p], p.title)
        |> Repo.all()

      assert ["hogwart", "owl post"] = results
    end

    test "score_key merges the fused score into a map select" do
      results =
        Post
        |> select([p], %{title: p.title})
        |> Torus.hybrid([p], [similarity: {[p.title], "hogwarts"}], score_key: :score)
        |> Repo.all()

      assert [%{title: "hogwarts wand", score: score} | _rest] = results
      assert_in_delta score, rrf(1), 1.0e-12
    end

    test "stays composable after fusion" do
      author = insert_author!(name: "Rita Skeeter")
      Repo.update_all(Post, set: [author_id: author.id])

      results =
        Post
        |> Torus.hybrid([p], [similarity: {[p.title], "hogwarts"}], limit: 2)
        |> where([p], p.title != "hogwart")
        |> preload(:author)
        |> Repo.all()

      assert [
               %Post{title: "hogwarts wand", author: %Author{name: "Rita Skeeter"}},
               %Post{title: "owl post"}
             ] = results
    end
  end

  describe "hybrid/4 - branch limits and determinism" do
    test "branch limit caps how many rows a branch contributes" do
      for index <- 1..30, do: insert_post!(title: "filler #{index} zzz")
      insert_post!(title: "hogwarts")

      results =
        Post
        |> Torus.hybrid([p], similarity: {[p.title], "hogwarts", limit: 5})
        |> select([p], p.title)
        |> Repo.all()

      assert length(results) == 5
      assert ["hogwarts" | _rest] = results
    end

    test "similarity skips rows where every searched column is NULL" do
      insert_post!(title: nil, body: nil)
      insert_post!(title: nil, body: "hogwarts castle")
      insert_post!(title: "hogwarts wand", body: nil)

      titles_and_bodies = fn query ->
        query |> select([p], {p.title, p.body}) |> Repo.all()
      end

      assert [{"hogwarts wand", nil}] =
               Post
               |> Torus.hybrid([p], similarity: {[p.title], "hogwarts"})
               |> titles_and_bodies.()

      assert [{nil, "hogwarts castle"}, {"hogwarts wand", nil}] =
               Post
               |> Torus.hybrid([p], similarity: {[p.title, p.body], "hogwarts"})
               |> titles_and_bodies.()
    end

    test "full_text keeps a matching row whose other searched column is NULL" do
      insert_post!(title: "hogwarts wand", body: nil)

      assert ["hogwarts wand"] =
               Post
               |> Torus.hybrid([p], full_text: {[p.title, p.body], "wand"})
               |> select([p], p.title)
               |> Repo.all()
    end

    test "ties within a branch rank deterministically by primary key" do
      posts = for _index <- 1..3, do: insert_post!(title: "same title")

      results =
        Post
        |> Torus.hybrid([p], similarity: {[p.title], "same title"})
        |> select([p, torus_hybrid: fused], {p.id, fused.score})
        |> Repo.all()

      assert Enum.map(results, &elem(&1, 0)) == Enum.map(posts, & &1.id)

      for {{_id, score}, rank} <- Enum.with_index(results, 1) do
        assert_in_delta score, rrf(rank), 1.0e-12
      end
    end

    test "returns the same order across runs" do
      for index <- 1..30, do: insert_post!(title: "filler #{index} zzz")
      insert_post!(title: "hogwarts")
      insert_post!(title: "hogwart")

      query =
        Post
        |> Torus.hybrid([p],
          full_text: {[p.title, p.body], "hogwarts"},
          similarity: {[p.title], "hogwarts"}
        )
        |> select([p], p.id)

      first_run = Repo.all(query)
      second_run = Repo.all(query)

      assert first_run == second_run
    end
  end

  describe "hybrid/4 - ordered index scans" do
    setup do
      Repo.query!("""
      CREATE TEMP TABLE indexed_documents ON COMMIT DROP AS
      SELECT id, ARRAY[id, id % 7, 1]::vector(3) AS embedding
      FROM generate_series(1, 5000) AS id
      """)

      Repo.query!("""
      CREATE INDEX indexed_documents_embedding_idx
      ON indexed_documents USING hnsw (embedding vector_l2_ops)
      """)

      Repo.query!("ANALYZE indexed_documents")
      Repo.query!("SET LOCAL random_page_cost = 1.1")

      %{vector: Pgvector.new([1, 1, 1])}
    end

    test "a filtered branch stays exact by default", %{vector: vector} do
      query =
        from(d in "indexed_documents")
        |> where([d], d.id > 2500)
        |> Torus.hybrid([d], [semantic: {d.embedding, vector}], primary_key: :id)
        |> select([d], d.id)

      assert Repo.all(query) == Enum.to_list(2501..2520)

      refute Torus.QueryInspector.explain_analyze(query, Repo) =~
               "indexed_documents_embedding_idx"
    end

    test "exact: false reads the branch's top rows from the index", %{vector: vector} do
      query =
        from(d in "indexed_documents")
        |> Torus.hybrid([d], [semantic: {d.embedding, vector, exact: false, limit: 5}],
          primary_key: :id
        )
        |> select([d], d.id)

      assert Torus.QueryInspector.explain_analyze(query, Repo) =~
               "Index Scan using indexed_documents_embedding_idx"

      # Before Postgres 17, a primary key tie-break here would rule out the index scan
      {sql, _params} = Repo.to_sql(:all, query)
      assert sql =~ ~s(ORDER BY "sort_value" LIMIT)
    end

    test "exact: false keeps the tie-break where no index can serve the branch" do
      {sql, _params} =
        Post
        |> Torus.hybrid([p], similarity: {[p.title], "wand", exact: false})
        |> select([p], p.id)
        |> then(&Repo.to_sql(:all, &1))

      assert sql =~ ~r/ORDER BY "sort_value" DESC NULLS LAST, \w+\."id" LIMIT/
    end

    # CI has no pg_textsearch, so the bm25 branches are checked by their SQL
    test "a filtered bm25 branch can use its index by default, and ranks before its limit" do
      queries = [
        Torus.hybrid(Post, [p],
          bm25: {p.body, "wand", index_name: "posts_body_idx", pre_filter: true}
        ),
        Torus.hybrid(Post, [p],
          bm25: {p.body, "wand", index_name: "posts_body_idx", score_threshold: -1.0}
        )
      ]

      for query <- queries do
        sql = bm25_branch_sql(query)

        refute sql =~ "+ 0"
        assert sql =~ ~r/ORDER BY "sort_value", \w+\."id"\)/
        assert sql =~ ~r/row_number\(\).* ORDER BY "rank" LIMIT \$/
      end
    end

    test "a limit on the base query doesn't cut a filtered bm25 branch short" do
      sql =
        Post
        |> limit(5)
        |> Torus.hybrid([p],
          bm25: {p.body, "wand", index_name: "posts_body_idx", pre_filter: true}
        )
        |> bm25_branch_sql()

      assert sql =~ ~r/ORDER BY "sort_value", \w+\."id"\)/
      assert sql =~ ~r/LIMIT 5$/
    end

    test "bm25 branches stay off their index without a filter or with exact: true" do
      queries = [
        Torus.hybrid(Post, [p], bm25: {p.body, "wand", index_name: "posts_body_idx"}),
        Torus.hybrid(Post, [p],
          bm25: {p.body, "wand", index_name: "posts_body_idx", pre_filter: true, exact: true}
        )
      ]

      for query <- queries do
        sql = bm25_branch_sql(query)

        assert sql =~ "+ 0"
        assert sql =~ ~r/ORDER BY "sort_value", \w+\."id" LIMIT \$/
      end
    end

    test "exact: false lets a bm25 index scan stop at the branch's limit" do
      sql =
        bm25_branch_sql(
          Torus.hybrid(Post, [p],
            bm25: {p.body, "wand", index_name: "posts_body_idx", pre_filter: true, exact: false}
          )
        )

      refute sql =~ "+ 0"
      assert sql =~ ~s(ORDER BY "sort_value" LIMIT $)
    end

    defp bm25_branch_sql(query) do
      {sql, _params} = Repo.to_sql(:all, select(query, [p], p.id))
      sql
    end
  end

  describe "hybrid/4 - caller imports" do
    test "a semantic branch compiles when only from/2 is imported" do
      code = """
      import Ecto.Query, only: [from: 2]
      import Torus

      from(p in TorusTest.Post, where: p.id > 0)
      |> hybrid([p], semantic: {p.embedding, Pgvector.new([1, 1, 1])})
      """

      assert {%Ecto.Query{}, _bindings} = Code.eval_string(code)
    end
  end

  describe "hybrid/4 - errors" do
    test "raises on a runtime (non-literal) branch list" do
      code = """
      import Ecto.Query
      import Torus
      alias TorusTest.Post

      searches = []
      Post |> Torus.hybrid([p], searches)
      """

      assert_raise RuntimeError, ~r/compile-time keyword list of search branches/, fn ->
        Code.eval_string(code, [], __ENV__)
      end
    end

    test "raises on an unsupported branch type" do
      code = """
      import Ecto.Query
      import Torus
      alias TorusTest.Post

      Post |> Torus.hybrid([p], ilike: {[p.title], "hog%"})
      """

      assert_raise RuntimeError, ~r/compile-time keyword list of search branches/, fn ->
        Code.eval_string(code, [], __ENV__)
      end
    end

    test "raises on the `order` branch option" do
      code = """
      import Ecto.Query
      import Torus
      alias TorusTest.Post

      Post |> Torus.hybrid([p], similarity: {[p.title], "hog", order: :asc})
      """

      assert_raise RuntimeError, ~r/`order` option is not supported/, fn ->
        Code.eval_string(code, [], __ENV__)
      end
    end

    test "raises on the `score_key` and `distance_key` branch options" do
      for branch <- [
            ~s|bm25: {p.title, "hog", score_key: :score}|,
            ~s|semantic: {p.embedding, "vector", distance_key: :distance}|
          ] do
        code = """
        import Ecto.Query
        import Torus
        alias TorusTest.Post

        Post |> Torus.hybrid([p], #{branch})
        """

        assert_raise RuntimeError, ~r/option is not supported in hybrid branches/, fn ->
          Code.eval_string(code, [], __ENV__)
        end
      end
    end

    test "raises on a malformed branch spec" do
      code = """
      import Ecto.Query
      import Torus
      alias TorusTest.Post

      Post |> Torus.hybrid([p], similarity: [p.title])
      """

      assert_raise RuntimeError, ~r/must be a `{qualifiers, term}`/, fn ->
        Code.eval_string(code, [], __ENV__)
      end
    end

    test "raises on invalid literal options" do
      for {options, message} <- [
            {~s|[k: "sixty"]|, ~r/`k` option must be a positive number/},
            {"[k: 0]", ~r/`k` option must be a positive number/},
            {"[limit: 0]", ~r/`limit` option must be a positive integer/},
            {~s|[limit: "5"]|, ~r/`limit` option must be a positive integer/},
            {"[score_key: nil]", ~r/`score_key` option must be a non-nil atom/}
          ] do
        code = """
        import Ecto.Query
        import Torus
        alias TorusTest.Post

        Post |> Torus.hybrid([p], [similarity: {[p.title], "hog"}], #{options})
        """

        assert_raise RuntimeError, message, fn ->
          Code.eval_string(code, [], __ENV__)
        end
      end
    end

    test "raises on invalid literal branch options" do
      for {branch_options, message} <- [
            {"exact: nil", ~r/`exact` option of a hybrid branch must be `true` or `false`/},
            {~s|weight: "2.0"|, ~r/`weight` of a hybrid branch must be a non-negative number/},
            {"weight: -1.0", ~r/`weight` of a hybrid branch must be a non-negative number/},
            {"limit: 0", ~r/`limit` of a hybrid branch must be a positive integer/},
            {"limit: 2.5", ~r/`limit` of a hybrid branch must be a positive integer/}
          ] do
        code = """
        import Ecto.Query
        import Torus
        alias TorusTest.Post

        Post |> Torus.hybrid([p], similarity: {[p.title], "hog", #{branch_options}})
        """

        assert_raise RuntimeError, message, fn ->
          Code.eval_string(code, [], __ENV__)
        end
      end
    end

    test "raises on a schemaless query without :primary_key" do
      assert_raise ArgumentError, ~r/schemaless query/, fn ->
        from(p in "posts")
        |> Torus.hybrid([p], similarity: {[p.title], "hogwarts"})
      end
    end

    test "raises on a non-numeric semantic pre_filter" do
      code = """
      import Ecto.Query
      import Torus
      alias TorusTest.Post

      Post |> Torus.hybrid([p], semantic: {p.embedding, "vector", pre_filter: "0.5"})
      """

      assert_raise RuntimeError, ~r/must be a number, got: "0.5"/, fn ->
        Code.eval_string(code, [], __ENV__)
      end
    end

    test "semantic branch raises on a non-Pgvector term" do
      assert_raise RuntimeError, ~r/should be a Pgvector struct/, fn ->
        Post |> Torus.hybrid([p], semantic: {p.embedding, "not a vector"})
      end
    end
  end
end
