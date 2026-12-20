defmodule Torus.QueryInspectorTest do
  use Torus.Case, async: true

  alias Torus.Test.Repo

  test "substituted_sql/2 - default" do
    assert ~s|SELECT p0."id", p0."title", p0."body", p0."embedding", p0."author_id" FROM "posts" AS p0 WHERE (p0."id" = 1)| =
             Post |> where(id: 1) |> Torus.QueryInspector.substituted_sql(Repo)
  end

  test "substituted_sql/2 - complex substitution" do
    int_array = [1, 2]
    binary_array = ["hello", "world"]

    assert ~s|SELECT p0."id", p0."title", p0."body", p0."embedding", p0."author_id" FROM "posts" AS p0 WHERE (p0."id" = ANY(ARRAY[1,2])) AND (p0."title" = ANY(ARRAY['hello','world'])) AND ((p0."title" ILIKE 'test%') OR 'false')| =
             Post
             |> where([p], p.id in ^int_array)
             |> where([p], p.title in ^binary_array)
             |> Torus.ilike([p], p.title, "test%")
             |> Torus.QueryInspector.substituted_sql(Repo)
  end

  test "substituted_sql/2 - a query with a vector runs as plain SQL" do
    for {title, vector} <- [{"near", [1.0, 0.1, 0.0]}, {"far", [0.0, 0.0, 1.0]}] do
      insert_post!(title: title, embedding: Pgvector.new(vector))
    end

    sql =
      Post
      |> Torus.hybrid([p], semantic: {p.embedding, Pgvector.new([1.0, 0.25, 0.0])})
      |> select([p], p.title)
      |> Torus.QueryInspector.substituted_sql(Repo)

    assert sql =~ "<-> '[1.0,0.25,0.0]'::vector"
    assert %{rows: [["near"], ["far"]]} = Repo.query!(sql)
  end

  test "substituted_sql/2 - a list of vectors runs as plain SQL" do
    near = Pgvector.new([1.0, 0.1, 0.0])
    insert_post!(title: "near", embedding: near)
    insert_post!(title: "far", embedding: Pgvector.new([0.0, 0.0, 1.0]))

    sql =
      Post
      |> where([p], p.embedding in ^[near])
      |> select([p], p.title)
      |> Torus.QueryInspector.substituted_sql(Repo)

    assert %{rows: [["near"]]} = Repo.query!(sql)
  end

  test "substituted_sql/2 - a term with quotes and placeholders runs as plain SQL" do
    insert_posts!(["it's $1 off", "its $1 off", "it's off"])
    term = "it's $1"

    query =
      Post
      |> where([p], p.id > ^0)
      |> Torus.ilike([p], p.title, term <> "%")
      |> select([p], p.title)

    assert %{rows: [["it's $1 off"]]} =
             query |> Torus.QueryInspector.substituted_sql(Repo) |> Repo.query!()

    assert ["it's $1 off"] = Repo.all(query)
  end

  test "substituted_sql/2 - leaves a literal placeholder without a param alone" do
    query = Post |> where([p], p.title == fragment("'costs $5'") and p.id > ^0)

    assert Torus.QueryInspector.substituted_sql(query, Repo) =~
             ~s{= 'costs $5') AND (p0."id" > 0)}
  end

  test "tap_sql/2 - prints SQL with params and returns the query" do
    id = 1
    query = Post |> where([p], p.id == ^id)

    output =
      ExUnit.CaptureIO.capture_io(fn ->
        assert ^query = Torus.QueryInspector.tap_sql(query, Repo)
      end)

    assert output =~ ~s|SELECT p0."id"|
    assert output =~ "Params: [1]"
  end

  test "explain_analyze/2 - default" do
    assert result =
             Post |> where(id: 1) |> Torus.QueryInspector.explain_analyze(Repo)

    assert result =~ "Execution Time"
  end
end
