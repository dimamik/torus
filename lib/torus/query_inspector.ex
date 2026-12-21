defmodule Torus.QueryInspector do
  @moduledoc """
  Helpers to debug your SQL queries. You can use this module both while creating the
  queries and directly in your running production shell once deployed, so that the
  explain analyze returns more accurate results.
  """

  alias Ecto.Adapters.SQL
  alias Ecto.{Query, Repo}

  @doc """
  Converts the query to SQL (with the parameters listed separately) and prints it to
  the console. Returns the query.
  """
  @spec tap_sql(Query.t(), Repo.t(), :all | :update_all | :delete_all) :: Query.t()
  def tap_sql(query, repo, kind \\ :all) do
    {sql, params} = SQL.to_sql(kind, repo, query)

    IO.puts(sql)
    IO.puts("Params: #{inspect(params)}")

    query
  end

  @doc """
  Runs explain analyze on the query and prints it to the console. Returns the query.

  **Runs the query!**
  """
  @spec tap_explain_analyze(Query.t(), Repo.t(), :all | :update_all | :delete_all) ::
          Query.t()
  def tap_explain_analyze(query, repo, kind \\ :all) do
    query
    |> explain_analyze(repo, kind)
    |> IO.puts()

    query
  end

  @doc """
  Returns explain analyze on the query.

  **Runs the query!**
  """
  def explain_analyze(query, repo, kind \\ :all) do
    SQL.explain(repo, kind, query, analyze: true)
  end

  @doc """
  Substitutes the parameters in the query and prints the SQL to the console. Returns the query.
  The SQL is in its raw form and can be directly executed by postgres.

  ## Example
      iex> Post
      ...> |> where(id: 1)
      ...> # ... Your complex query
      ...> |> Torus.QueryInspector.tap_substituted_sql(Torus.Test.Repo)
      ...> |> Repo.all()
  """
  def tap_substituted_sql(query, repo, kind \\ :all) do
    query
    |> substituted_sql(repo, kind)
    |> IO.puts()

    query
  end

  @doc """
  Substitutes the params into the SQL.

  ## Examples

      iex> Post |> where(id: 1) |> Torus.QueryInspector.substituted_sql(Torus.Test.Repo)
      "SELECT p0.\"id\", p0.\"title\", p0.\"body\", p0.\"author_id\" FROM \"posts\" AS p0 WHERE (p0.\"id\" = 1)"
  """
  @spec substituted_sql(Query.t(), Repo.t(), :all | :update_all | :delete_all) ::
          String.t()
  def substituted_sql(query, repo, kind \\ :all) do
    {raw_log, params} = SQL.to_sql(kind, repo, query)
    params = List.to_tuple(params)

    # One pass, so a `$1` inside an already substituted value stays as it is
    Regex.replace(~r/\$(\d+)/, raw_log, fn placeholder, position ->
      index = String.to_integer(position) - 1

      if index in 0..(tuple_size(params) - 1)//1,
        do: params |> elem(index) |> to_postgres_string(),
        else: placeholder
    end)
  end

  defp to_postgres_string(list) when is_list(list) do
    "ARRAY[#{Enum.map_join(list, ",", &to_postgres_string/1)}]"
  end

  defp to_postgres_string(number) when is_number(number) do
    "#{number}"
  end

  defp to_postgres_string(vector) when is_struct(vector, Pgvector) do
    "'[#{vector |> Pgvector.to_list() |> Enum.join(",")}]'::vector"
  end

  defp to_postgres_string(string) when is_binary(string) do
    "'#{String.replace(string, "'", "''")}'"
  end

  defp to_postgres_string(value) do
    "'#{value}'"
  end
end
