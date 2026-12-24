# Extract lineage from SQL using sqlglot

Internal function that calls the bundled Python module (built on
sqlglot.lineage) to parse SQL and trace each output column to its source
columns.

## Usage

``` r
extract_lineage_from_sql(
  sql,
  dialect = "duckdb",
  schema = NULL,
  include_indirect = FALSE,
  exact_names = FALSE
)
```

## Arguments

- sql:

  SQL query string

- dialect:

  SQL dialect

- schema:

  Optional named list mapping table names to column vectors

- include_indirect:

  Also collect filter/join/group/sort columns?

- exact_names:

  Take a name in `schema` as it stands when the query does not show
  whether it needs quotes? Otherwise it is folded the way the database
  folds bare names.

## Value

List containing tables, columns, sql, and dialect
