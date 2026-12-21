defmodule Torus.PinnedValuesTest do
  use Torus.Case, async: true

  setup do
    %{
      term: "wand",
      vector: Pgvector.new([1.0, 0.0, 0.0]),
      cutoff: 0.5,
      weight: 2.0,
      count: 5,
      index_name: "posts_body_bm25_idx"
    }
  end

  test "pattern matching and similarity build the same query from pinned values", %{term: term} do
    assert_same_sql(
      Torus.ilike(Post, [p], p.title, term),
      Torus.ilike(Post, [p], p.title, ^term)
    )

    assert_same_sql(Torus.like(Post, [p], p.title, term), Torus.like(Post, [p], p.title, ^term))

    assert_same_sql(
      Torus.similar_to(Post, [p], p.title, term),
      Torus.similar_to(Post, [p], p.title, ^term)
    )

    assert_same_sql(
      Torus.similarity(Post, [p], [p.title, p.body], term, pre_filter: true),
      Torus.similarity(Post, [p], [p.title, p.body], ^term, pre_filter: true)
    )

    assert_same_sql(
      select(Post, [p], Torus.substring(p.title, term, "\\")),
      select(Post, [p], Torus.substring(p.title, ^term, ^"\\"))
    )
  end

  test "full text, highlight and bm25 build the same query from pinned values", context do
    %{term: term, cutoff: cutoff, index_name: index_name} = context

    assert_same_sql(
      Torus.full_text(Post, [p], [p.title, p.body], term, rank_key: :rank),
      Torus.full_text(Post, [p], [p.title, p.body], ^term, rank_key: :rank)
    )

    assert_same_sql(
      select(Post, [p], Torus.highlight(p.title, term, type: :substring)),
      select(Post, [p], Torus.highlight(p.title, ^term, type: :substring))
    )

    assert_same_sql(
      Torus.bm25(Post, [p], p.body, term, index_name: index_name, score_threshold: cutoff),
      Torus.bm25(Post, [p], p.body, ^term, index_name: ^index_name, score_threshold: ^cutoff)
    )
  end

  test "semantic and hybrid build the same query from pinned values", context do
    %{term: term, vector: vector, cutoff: cutoff, weight: weight, count: count} = context

    assert_same_sql(
      Torus.semantic(Post, [p], p.embedding, vector, pre_filter: cutoff),
      Torus.semantic(Post, [p], p.embedding, ^vector, pre_filter: ^cutoff)
    )

    assert_same_sql(
      Torus.hybrid(
        Post,
        [p],
        [
          similarity: {p.title, term, weight: weight, limit: count},
          full_text: {[p.title, p.body], term},
          semantic: {p.embedding, vector, pre_filter: cutoff}
        ],
        k: count,
        limit: count
      ),
      Torus.hybrid(
        Post,
        [p],
        [
          similarity: {p.title, ^term, weight: ^weight, limit: ^count},
          full_text: {[p.title, p.body], ^term},
          semantic: {p.embedding, ^vector, pre_filter: ^cutoff}
        ],
        k: ^count,
        limit: ^count
      )
    )
  end

  test "a runtime bm25 score_threshold compiles without type warnings" do
    {_result, diagnostics} =
      Code.with_diagnostics(fn ->
        Code.compile_string("""
        defmodule Torus.PinnedValuesTest.RuntimeThreshold do
          import Ecto.Query
          import Torus

          def query(term) do
            cutoff = -1.0

            TorusTest.Post
            |> Torus.bm25([p], p.body, ^term, index_name: "posts_body_idx", score_threshold: ^cutoff)
          end
        end
        """)
      end)

    assert [] = Enum.filter(diagnostics, &(&1.message =~ "cutoff"))
  end

  describe "semantic/5 - pre_filter" do
    @no_cutoff :none

    setup do
      insert_post!(title: "near", embedding: Pgvector.new([1.0, 0.0, 0.0]))
      insert_post!(title: "far", embedding: Pgvector.new([0.0, 0.0, 1.0]))
      :ok
    end

    test "takes a runtime cutoff", %{vector: vector} do
      cutoff = 0.5

      assert ["near"] =
               Post
               |> Torus.semantic([p], p.embedding, vector, pre_filter: cutoff)
               |> select([p], p.title)
               |> Repo.all()
    end

    test "applies an integer cutoff", %{vector: vector} do
      assert ["near"] =
               Post
               |> Torus.semantic([p], p.embedding, vector, pre_filter: 1)
               |> select([p], p.title)
               |> Repo.all()
    end

    test "skips the filter for a :none that is not a literal", %{vector: vector} do
      cutoff = :none

      for query <- [
            Torus.semantic(Post, [p], p.embedding, vector, pre_filter: @no_cutoff),
            Torus.semantic(Post, [p], p.embedding, vector, pre_filter: cutoff)
          ] do
        assert ["near", "far"] = query |> select([p], p.title) |> Repo.all()
      end
    end

    test "rejects a cutoff that is not a number", %{vector: vector} do
      cutoff = "0.5"

      assert_raise RuntimeError, ~r/must be a number, got: "0.5"/, fn ->
        Torus.semantic(Post, [p], p.embedding, vector, pre_filter: cutoff)
      end
    end
  end

  defp assert_same_sql(plain, pinned) do
    assert Repo.to_sql(:all, plain) == Repo.to_sql(:all, pinned)
  end
end
