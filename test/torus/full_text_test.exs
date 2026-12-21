defmodule Torus.FullTextTest do
  @moduledoc false
  use Torus.Case, async: true

  describe "full_text/5 - language" do
    test ":language - defaults to `\"english\"`" do
      insert_post!(title: "magic's most wanted witches")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 WHERE (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN TRUE\n    ELSE to_tsvector('english', p0.\"title\") @@ (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery\nEND\n OR 'false') ORDER BY (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN 1\n    ELSE ts_rank_cd(setweight(to_tsvector('english', p0.\"title\"), 'A'), (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery, 4)\nEND) DESC NULLS LAST\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], p.title, "magic")
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert ^sql =
               Post
               |> Torus.full_text([p], p.title, "magic", language: "english")
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert "magic's most wanted witches" =
               Post
               |> Torus.full_text([p], p.title, "magic")
               |> select([p], p.title)
               |> Repo.one!()
    end

    test ":language - accepts other languages" do
      insert_post!(title: "magiens mest eftersøgte hekse")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 WHERE (CASE\n    WHEN trim(websearch_to_tsquery('danish', 'magien')::text) = '' THEN TRUE\n    ELSE to_tsvector('danish', p0.\"title\") @@ (websearch_to_tsquery('danish', 'magien')::text || ':*')::tsquery\nEND\n OR 'false') ORDER BY (CASE\n    WHEN trim(websearch_to_tsquery('danish', 'magien')::text) = '' THEN 1\n    ELSE ts_rank_cd(setweight(to_tsvector('danish', p0.\"title\"), 'A'), (websearch_to_tsquery('danish', 'magien')::text || ':*')::tsquery, 4)\nEND) DESC NULLS LAST\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], p.title, "magien", language: "danish")
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert "magiens mest eftersøgte hekse" =
               Post
               |> Torus.full_text([p], p.title, "magien", language: "danish")
               |> select([p], p.title)
               |> Repo.one!()
    end
  end

  describe "full_text/5 - filter_type" do
    test ":filter_type - defaults to `or`" do
      insert_post!(title: "magic is real")
      insert_post!(body: "hogwarts magic is in our hearts")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 WHERE (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN TRUE\n    ELSE to_tsvector('english', p0.\"body\") @@ (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery\nEND\n OR (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN TRUE\n    ELSE to_tsvector('english', p0.\"title\") @@ (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery\nEND\n OR 'false')) ORDER BY (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN 1\n    ELSE ts_rank_cd(setweight(COALESCE(to_tsvector('english', p0.\"title\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', p0.\"body\"), ''), 'B'), (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery, 4)\nEND) DESC NULLS LAST\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic")
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert ^sql =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic", filter_type: :or)
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert ["magic is real", nil] =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic")
               |> order_by([p], p.id)
               |> select([p], p.title)
               |> Repo.all()
    end

    test ":filter_type - `:concat`" do
      insert_post!(title: "magic is real")
      insert_post!(title: "Dumbledore!", body: "hogwarts magic is in our hearts")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 WHERE (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN TRUE\n    ELSE setweight(to_tsvector('english', COALESCE(p0.\"title\", '')), 'A') || setweight(to_tsvector('english', COALESCE(p0.\"body\", '')), 'B') @@ (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery\nEND\n) ORDER BY (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN 1\n    ELSE ts_rank_cd(setweight(COALESCE(to_tsvector('english', p0.\"title\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', p0.\"body\"), ''), 'B'), (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery, 4)\nEND) DESC NULLS LAST\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic", filter_type: :concat)
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert ["magic is real", "Dumbledore!"] =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic", filter_type: :concat)
               |> select([p], p.title)
               |> Repo.all()
    end

    test ":filter_type - `:concat` with an empty term" do
      assert [] =
               Post
               |> Torus.full_text([p], [p.title, p.body], "", filter_type: :concat)
               |> select([p], p.title)
               |> Repo.all()
    end

    test ":filter_type - `:none`" do
      insert_post!(title: "magic is real")
      insert_post!(title: "Dumbledore!", body: "hogwarts magic is in our hearts")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 ORDER BY (CASE\n    WHEN trim(websearch_to_tsquery('english', 'magic')::text) = '' THEN 1\n    ELSE ts_rank_cd(setweight(COALESCE(to_tsvector('english', p0.\"title\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', p0.\"body\"), ''), 'B'), (websearch_to_tsquery('english', 'magic')::text || ':*')::tsquery, 4)\nEND) DESC NULLS LAST\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic", filter_type: :none)
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      # "magic is real" matches in its title; its NULL body must not push it last
      assert ["magic is real", "Dumbledore!"] =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic", filter_type: :none)
               |> select([p], p.title)
               |> Repo.all()
    end

    test "ranks a jsonb column that can be NULL" do
      insert_post!(title: "magic is real")
      insert_post!(title: "Dumbledore!", body: "hogwarts magic is in our hearts")

      assert ["magic is real", "Dumbledore!"] =
               Post
               |> Torus.full_text([p], [p.title, fragment("to_jsonb(?)", p.body)], "magic")
               |> select([p], p.title)
               |> Repo.all()
    end
  end

  describe "full_text/5 - order" do
    test "order: :desc ranks a row with a NULL column by its other columns" do
      insert_post!(title: "magic magic")
      insert_post!(title: "Dumbledore", body: "full of magic")

      assert ["magic magic", "Dumbledore"] =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic")
               |> select([p], p.title)
               |> Repo.all()
    end
  end

  describe "full_text/5 - mixed" do
    test "complex prefix-search" do
      insert_post!(title: "magic is real")
      insert_post!(title: "Dumbledore!", body: "hogwarts magic is in our hearts")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 WHERE (CASE\n    WHEN trim(plainto_tsquery('danish', 'magic')::text) = '' THEN TRUE\n    ELSE setweight(to_tsvector('danish', COALESCE(p0.\"title\", '')), 'B') || setweight(to_tsvector('danish', COALESCE(p0.\"body\", '')), 'B') @@ (plainto_tsquery('danish', 'magic')::text || ':*')::tsquery\nEND\n) ORDER BY (CASE\n    WHEN trim(plainto_tsquery('danish', 'magic')::text) = '' THEN 1\n    ELSE ts_rank(setweight(COALESCE(to_tsvector('danish', p0.\"title\"), ''), 'B') || setweight(COALESCE(to_tsvector('danish', p0.\"body\"), ''), 'B'), (plainto_tsquery('danish', 'magic')::text || ':*')::tsquery, 12)\nEND) ASC\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], [p.title, p.body], "magic",
                 filter_type: :concat,
                 language: "danish",
                 prefix_search: true,
                 term_function: :plainto_tsquery,
                 rank_function: :ts_rank,
                 rank_weights: [:B, :B],
                 rank_normalization: 12,
                 order: :asc
               )
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()
    end

    test "complex non-prefix or search" do
      author_a = insert_author!(name: "J.K. Rowling")
      author_b = insert_author!(name: "Another magician")
      insert_post!(title: "magic is real", author: author_a)

      insert_post!(
        title: "Dumbledore!",
        body: "hogwarts magic is in our hearts",
        author: author_b
      )

      # Both rows match "magic" once at weight A, so they tie; a NULL body used to
      # push "magic is real" last
      assert ["magic is real", "Dumbledore!"] =
               Post
               |> join(:inner, [p], a in assoc(p, :author))
               |> Torus.full_text([p, a], [p.title, p.body, a.name], "magic",
                 filter_type: :or,
                 language: "english",
                 prefix_search: false,
                 term_function: :phraseto_tsquery,
                 rank_function: :ts_rank_cd,
                 rank_weights: [:A, :A, :B],
                 order: :desc
               )
               |> order_by([p], p.id)
               |> select([p], p.title)
               |> Repo.all()

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 INNER JOIN \"authors\" AS a1 ON a1.\"id\" = p0.\"author_id\" WHERE (to_tsvector('english', a1.\"name\") @@ (phraseto_tsquery('english', 'magic'))::tsquery OR (to_tsvector('english', p0.\"body\") @@ (phraseto_tsquery('english', 'magic'))::tsquery OR (to_tsvector('english', p0.\"title\") @@ (phraseto_tsquery('english', 'magic'))::tsquery OR 'false'))) ORDER BY ts_rank_cd(setweight(COALESCE(to_tsvector('english', p0.\"title\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', p0.\"body\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', a1.\"name\"), ''), 'B'), (phraseto_tsquery('english', 'magic'))::tsquery, 4) DESC NULLS LAST"

      assert ^sql =
               Post
               |> join(:inner, [p], a in assoc(p, :author))
               |> Torus.full_text([p, a], [p.title, p.body, a.name], "magic",
                 filter_type: :or,
                 language: "english",
                 prefix_search: false,
                 term_function: :phraseto_tsquery,
                 rank_function: :ts_rank_cd,
                 rank_weights: [:A, :A, :B],
                 order: :desc
               )
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()
    end

    test "complex non-prefix concat search" do
      author_a = insert_author!(name: "J.K. Rowling")
      author_b = insert_author!(name: "Another magician")
      insert_post!(title: "magic is real", author: author_a)

      insert_post!(
        title: "Dumbledore!",
        body: "hogwarts magic is in our hearts",
        author: author_b
      )

      assert ["magic is real", "Dumbledore!"] =
               Post
               |> join(:inner, [p], a in assoc(p, :author))
               |> Torus.full_text([p, a], [p.title, p.body, a.name], "magic",
                 filter_type: :concat,
                 language: "english",
                 prefix_search: false,
                 term_function: :phraseto_tsquery,
                 rank_function: :ts_rank_cd,
                 rank_weights: [:A, :A, :B],
                 order: :desc
               )
               |> order_by([p], p.id)
               |> select([p], p.title)
               |> Repo.all()

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 INNER JOIN \"authors\" AS a1 ON a1.\"id\" = p0.\"author_id\" WHERE (setweight(to_tsvector('english', COALESCE(p0.\"title\", '')), 'A') || setweight(to_tsvector('english', COALESCE(p0.\"body\", '')), 'A') || setweight(to_tsvector('english', COALESCE(a1.\"name\", '')), 'B') @@ (phraseto_tsquery('english', 'magic'))::tsquery) ORDER BY ts_rank_cd(setweight(COALESCE(to_tsvector('english', p0.\"title\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', p0.\"body\"), ''), 'A') || setweight(COALESCE(to_tsvector('english', a1.\"name\"), ''), 'B'), (phraseto_tsquery('english', 'magic'))::tsquery, 4) DESC NULLS LAST"

      assert ^sql =
               Post
               |> join(:inner, [p], a in assoc(p, :author))
               |> Torus.full_text([p, a], [p.title, p.body, a.name], "magic",
                 filter_type: :concat,
                 language: "english",
                 prefix_search: false,
                 term_function: :phraseto_tsquery,
                 rank_function: :ts_rank_cd,
                 rank_weights: [:A, :A, :B],
                 order: :desc
               )
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()
    end
  end

  describe "full_text/5 - stored" do
    test "default version" do
      insert_post!(title: "Hogwarts Shocker", body: "A spell disrupts the Quidditch Cup.")
      insert_post!(title: "Diagon Bombshell", body: "Secrets uncovered in the heart of Hogwarts.")
      insert_post!(title: "Completely unrelated", body: "No magic here!")

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 WHERE (CASE\n    WHEN trim(websearch_to_tsquery('english', 'uncov hogwar')::text) = '' THEN TRUE\n    ELSE p0.\"tsv\" @@ (websearch_to_tsquery('english', 'uncov hogwar')::text || ':*')::tsquery\nEND\n OR 'false') ORDER BY (CASE\n    WHEN trim(websearch_to_tsquery('english', 'uncov hogwar')::text) = '' THEN 1\n    ELSE ts_rank_cd(setweight(p0.\"tsv\", 'A'), (websearch_to_tsquery('english', 'uncov hogwar')::text || ':*')::tsquery, 4)\nEND) DESC NULLS LAST\n"

      assert ^sql =
               Post
               |> Torus.full_text([p], [p.tsv], "uncov hogwar", stored: true)
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()

      assert ["Diagon Bombshell"] =
               Post
               |> Torus.full_text([p], [p.tsv], "uncov hogwar", stored: true)
               |> select([p], p.title)
               |> Repo.all()
    end

    test "complex non-prefix concat search" do
      author_a = insert_author!(name: "J.K. Rowling")
      author_b = insert_author!(name: "Another magician")
      insert_post!(title: "magic is real", author: author_a)

      insert_post!(
        title: "Dumbledore!",
        body: "hogwarts magic is in our hearts",
        author: author_b
      )

      assert ["magic is real", "Dumbledore!"] =
               Post
               |> join(:inner, [p], a in assoc(p, :author))
               |> Torus.full_text([p, a], [p.tsv], "magic",
                 stored: true,
                 filter_type: :concat,
                 language: "english",
                 prefix_search: false,
                 term_function: :phraseto_tsquery,
                 rank_function: :ts_rank_cd,
                 rank_weights: [:A, :A, :B],
                 order: :desc
               )
               |> order_by([p], p.id)
               |> select([p], p.title)
               |> Repo.all()

      sql =
        "SELECT p0.\"title\" FROM \"posts\" AS p0 INNER JOIN \"authors\" AS a1 ON a1.\"id\" = p0.\"author_id\" WHERE (setweight(COALESCE(p0.\"title\", ''), 'A') || setweight(COALESCE(p0.\"body\", ''), 'A') || setweight(COALESCE(a1.\"name\", ''), 'B') @@ (phraseto_tsquery('english', 'magic'))::tsquery) ORDER BY ts_rank_cd(setweight(COALESCE(p0.\"title\", ''), 'A') || setweight(COALESCE(p0.\"body\", ''), 'A') || setweight(COALESCE(a1.\"name\", ''), 'B'), (phraseto_tsquery('english', 'magic'))::tsquery, 4) DESC NULLS LAST"

      assert ^sql =
               Post
               |> join(:inner, [p], a in assoc(p, :author))
               |> Torus.full_text([p, a], [p.title, p.body, a.name], "magic",
                 stored: true,
                 filter_type: :concat,
                 language: "english",
                 prefix_search: false,
                 term_function: :phraseto_tsquery,
                 rank_function: :ts_rank_cd,
                 rank_weights: [:A, :A, :B],
                 order: :desc
               )
               |> select([p], p.title)
               |> QueryInspector.substituted_sql()
    end
  end
end
