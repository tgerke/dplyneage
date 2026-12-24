# Harvest table schemas from a database connection

Lists the columns of each base table referenced by the query so sqlglot
can resolve unqualified columns and expand `*`, with their database
types when a zero-row probe query can report them. A table the
connection cannot list takes its columns from `known`. Returns NULL if
the schema cannot be determined (lineage extraction still works, with
reduced attribution accuracy).

## Usage

``` r
harvest_schema(con, sql, dialect = "duckdb", known = list())
```

## Arguments

- con:

  A DBI connection

- sql:

  SQL query string

- dialect:

  SQL dialect

- known:

  Column names the dbplyr query already holds: a list of character
  vectors named by table

## Value

Named list mapping table names to named lists of column types (or bare
character vectors of columns when types are unavailable), or NULL
