# Changelog

## dplyneage 0.4.0

This release traces dtplyr, duckplyr, and arrow pipelines, carries
column labels through lineage, and adds
[`lineage_check()`](https://tgerke.github.io/dplyneage/reference/lineage_check.md),
so a CI job can fail when lineage changes. It also repairs raw SQL
input, which lost edges with current releases of sqlglot.

### Breaking changes

- `install_sqlglot()` is gone. It has been a no-op that only warned,
  because reticulate provisions sqlglot by itself. Delete any calls to
  it.

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  has a new `labels` argument after `schema`. Calls that pass
  `show_sql`, `engine`, or `include_indirect` by position need to move
  them along by one.
  ([\#15](https://github.com/tgerke/dplyneage/issues/15))

- `dialect` in
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  defaults to `NULL`, which takes the dialect from a lazy table’s
  database connection. A Postgres
  [`tbl()`](https://dplyr.tidyverse.org/reference/tbl.html) that fell
  back to sqlglot used to be parsed as duckdb SQL unless you passed
  `dialect = "postgres"` yourself. SQL strings and unrecognized
  connections are still read as duckdb.

- [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  documents have a new layout. They start with a `format_version`,
  currently 1, which goes up only when a change would break an existing
  reader. `metadata$sql` is gone: `metadata$models` now holds the `sql`,
  `engine`, and `dialect` of each model, for single queries and
  pipelines alike. ([\#4](https://github.com/tgerke/dplyneage/issues/4))

- [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  puts each dataset in the namespace of its database. `namespace`
  defaults to `NULL`, which uses an address captured from the table’s
  connection, such as `postgres://host:port` or `duckdb:<path>`. Local
  frames and the job keep the old default, `"dplyneage"`, and a string
  still overrides everything.
  ([\#6](https://github.com/tgerke/dplyneage/issues/6))

- [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  lists filter, join, group, and sort columns once, in the `dataset`
  array of the `columnLineage` facet, as the specification asks. They
  used to repeat in the `inputFields` of every output column.
  ([\#7](https://github.com/tgerke/dplyneage/issues/7))

- The sqlglot engine needs sqlglot 26.0.0 or later. Most queries failed
  on the 23.0.0 declared before. The range now also ends at 30.41, the
  newest release this version was tested on, because sqlglot changes
  behavior in minor releases. If reticulate manages Python for you,
  there is nothing to do. A newer sqlglot in an environment of your own
  still runs, with a warning.

### New features

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  reads three more lazy backends. dtplyr `lazy_dt()` pipelines and arrow
  queries are traced in R and need no Python. A duckplyr frame is
  rendered to duckdb SQL for the sqlglot engine, so it needs reticulate.
  In-memory sources without a name show up as `df` or `arrow_table`, so
  `lazy_dt(df, name = )` is worth passing. A dtplyr or arrow step that
  cannot be traced is an error with an explanation, because neither
  backend produces SQL that sqlglot could read instead.
  [`?extract_lineage`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  lists what every engine traces.
  ([\#14](https://github.com/tgerke/dplyneage/issues/14))

- Column labels travel through lineage.
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  reads `label` attributes from local frames (the haven and labelled
  convention) and column comments from a live duckdb or Postgres
  connection. The new `labels` argument, as in
  `list(orders = c(amount = "Order amount in USD"))`, wins over both. A
  column that is only renamed or selected keeps its label and its type.
  Hovering a column in
  [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  shows them, and
  [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  and
  [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  export them. ([\#15](https://github.com/tgerke/dplyneage/issues/15))

- New `lineage_check(old, new)` turns a comparison into a CI gate. It
  prints one line per finding, errors when the changes reach the level
  set by `fail_on`, and annotates the run on GitHub Actions. The article
  [lineage checks in
  CI](https://tgerke.github.io/dplyneage/articles/lineage-ci.html) has a
  job to copy. ([\#3](https://github.com/tgerke/dplyneage/issues/3))

- [`lineage_diff()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md)
  says how much each change matters. A new `severity` column is
  `"breaking"` when the removed or changed column fed something
  downstream or belonged to a target table, and `"non-breaking"`
  otherwise. ([\#2](https://github.com/tgerke/dplyneage/issues/2))

- [`lineage_diff()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md)
  compares what edges compute. Rewriting `sum(amount)` to `mean(amount)`
  used to print “No lineage changes”; it is now reported in the new
  `changed_edges` element. New
  [`lineage_has_changes()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md)
  answers whether anything changed at all.

- New
  [`lineage_from_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  reads a
  [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  document back into a lineage object, so a committed file can be the
  old side of
  [`lineage_diff()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md)
  and
  [`lineage_check()`](https://tgerke.github.io/dplyneage/reference/lineage_check.md).
  ([\#19](https://github.com/tgerke/dplyneage/issues/19))

- New
  [`lineage_unused()`](https://tgerke.github.io/dplyneage/reference/lineage_unused.md)
  lists the columns of source and intermediate tables that no target
  depends on.
  [`lineage_upstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)
  and
  [`lineage_downstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)
  accept a table name as well as a column, and trace all of its columns
  at once. ([\#12](https://github.com/tgerke/dplyneage/issues/12))

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  warns when a source table resembles another model in the list but does
  not match its name, such as a model named `silver` that is read back
  as `main.silver`. The two used to come out disconnected with no hint
  why. Naming the model `"main.silver"` connects them.

- A pipeline on a local data frame can be traced without a database, by
  starting from `dbplyr::tbl_lazy(df, name = "df")`. This already
  worked; the error for a plain data frame and
  [`vignette("getting-started")`](https://tgerke.github.io/dplyneage/articles/getting-started.md)
  now say so.

- Two new articles follow lineage through a whole project: [in a targets
  pipeline](https://tgerke.github.io/dplyneage/articles/targets-lineage.html)
  ([\#16](https://github.com/tgerke/dplyneage/issues/16)) and [stored
  next to the data in
  ducklake](https://tgerke.github.io/dplyneage/articles/ducklake-versioned-lineage.html)
  ([\#20](https://github.com/tgerke/dplyneage/issues/20)).

### Diagrams

- Long tables stay readable. A table with more than 15 columns opens
  with the columns it only passes along folded into one row, such as “23
  unchanged”, which a click opens in place. `fold_over` sets the limit,
  and `Inf` turns folding off. Only the drawing changes:
  [`lineage_edges()`](https://tgerke.github.io/dplyneage/reference/lineage_edges.md),
  [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md),
  [`lineage_diff()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md),
  and the other exports return the same data.

- A magnifier in the zoom controls searches the columns by name, zooms
  to the one you pick, and traces it. `search_button = FALSE` hides it.

- With `include_indirect = TRUE`, each filter, join, grouping, or sort
  column draws one dashed edge into the table’s header. It used to draw
  one to every output column. Aggregation edges are now solid, because
  the legend says dashed means indirect. `animated = TRUE` still works
  in
  [`create_column_edge()`](https://tgerke.github.io/dplyneage/reference/create_column_edge.md).

- Lines no longer look joined to columns they have nothing to do with.
  Rows of neighboring tables often sat level, so a line leaving a table
  could read as one with the line entering the next. A table now shifts
  by half a row or less when that would happen, or when a line would run
  through a label, and so can a position set in
  [`create_table_node()`](https://tgerke.github.io/dplyneage/reference/create_table_node.md).
  Lines that run upward side by side no longer cross each other, and a
  line that skips a table turns just before its target.

- Clicking a column in
  [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  isolates everything upstream and downstream of it. Click it again,
  click the background, or press Escape to let go. In Shiny, the column
  arrives as `input$<outputId>_selected`, a list with `table` and
  `column`. ([\#10](https://github.com/tgerke/dplyneage/issues/10),
  [\#11](https://github.com/tgerke/dplyneage/issues/11))

- [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  has a dark palette (`theme = "dark"`, or `"auto"` to follow the
  viewer’s system setting), an overview map (`minimap = TRUE`), a
  legend, and a button that downloads the diagram as a PNG. The legend
  and the button are on by default. Set `legend` or `export_button` to
  `FALSE` to drop them.
  ([\#11](https://github.com/tgerke/dplyneage/issues/11))

- Hovering an edge shows its full expression and transformation type.
  The expression of a computed column is printed once, beside the row it
  feeds. It used to repeat on every incoming edge and print over other
  labels.

- The static SVG drawn when the React Flow bundle cannot load is now a
  complete diagram, with table boxes, column rows, and edges that end at
  their columns. ([\#13](https://github.com/tgerke/dplyneage/issues/13))

- Viewers can no longer change a diagram’s content by drawing an edge or
  by pressing Backspace on a selected table.

- Diagrams refit when their container changes size after the first draw,
  and edges stay attached to their columns inside an element scaled by
  CSS, such as a Quarto revealjs slide. Rendering a diagram again in
  Shiny no longer leaks the previous one.

- Tables named `constructor`, `valueOf`, and the like no longer blank
  the whole diagram. JavaScript objects come with those names built in.

- The bundled React Flow moves from 12.10.0 to 12.12.1.

### OpenLineage

- New
  [`lineage_emit()`](https://tgerke.github.io/dplyneage/reference/lineage_emit.md)
  posts events to an OpenLineage backend. `url` and `api_key` fall back
  to the `OPENLINEAGE_URL` and `OPENLINEAGE_API_KEY` environment
  variables, and it needs the httr2 package. The article [OpenLineage
  export and catalog
  round-trips](https://tgerke.github.io/dplyneage/articles/openlineage.html)
  sends a graph to Marquez and reads it back.
  ([\#9](https://github.com/tgerke/dplyneage/issues/9))

- [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  can describe a pipeline without reporting a run. `events = "job"`
  writes one `JobEvent` per model and `events = "dataset"` one
  `DatasetEvent` per dataset. More than one event comes out as NDJSON,
  one per line. ([\#8](https://github.com/tgerke/dplyneage/issues/8))

- Events carry the query and its dialect, a job type, and column types
  where they are known. New arguments `event_type`, `nominal_time`, and
  `parent` set the matching fields of a run event, and `output_name`
  names the output dataset of a single query after the table it lands
  in. ([\#6](https://github.com/tgerke/dplyneage/issues/6),
  [\#7](https://github.com/tgerke/dplyneage/issues/7))

- A column that affects a result in more than one way, for example
  filtered and sorted on, keeps every kind. Only the first was recorded
  before.
  [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  lists them in a `transformations` array on the edge, and
  [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  in the `columnLineage` facet.
  ([\#18](https://github.com/tgerke/dplyneage/issues/18))

### Bug fixes

- Queries without a schema trace again on current sqlglot. sqlglot 30.19
  renamed an attribute dplyneage reads, 30.22 stopped attributing bare
  column names when a table’s columns are unknown, and 30.25 began
  rejecting a query when one of those names is also an output alias, as
  in `SELECT COALESCE(amount, 0) AS amount FROM orders`. Raw SQL lost
  some or all of its edges, and set operations could error. dplyneage
  now settles what a bare name refers to before sqlglot sees the query:
  a column the query already reads, then an earlier alias, then the only
  table whose columns are unknown. A name that several tables could own
  is left untraced, and the rest of the query still traces. Two kinds of
  answer change as a result. A column now beats an alias of the same
  name, so `SELECT a + b AS a, a * 2 AS c` traces `c` to `a` alone, and
  a schema that covers only some of the tables settles names it used to
  leave open.

- Columns trace through `SELECT *` without a schema. Two stars in a row,
  as in
  `WITH src AS (SELECT * FROM orders), kept AS (SELECT * FROM src WHERE qty > 1) SELECT id FROM kept`,
  lost every edge with no warning. A single star traced every column to
  `orders.*` and dropped the filters. Each column now traces to the
  table column of the same name. When a star covers several tables that
  could own a column, its edges still start from `*`.

- Simulated dbplyr tables keep all their columns on the sqlglot engine.
  A
  [`dbplyr::tbl_lazy()`](https://dbplyr.tidyverse.org/reference/tbl_lazy.html)
  table has no database that can list its columns, so the `SELECT *`
  that a [`filter()`](https://dplyr.tidyverse.org/reference/filter.html)
  renders could not be expanded. The columns went missing, both with
  `engine = "sqlglot"` and when the default engine fell back to sqlglot,
  and the warning advised passing a dbplyr table. Right, full, and
  three-table joins lost edges with no warning. The column names now
  come from the table itself. A `schema` argument still wins, and a real
  connection still supplies column names and types.

- The sqlglot engine compares names the way each database does. On
  Postgres, Snowflake, and Oracle, `"Amount"` in quotes is a different
  column from `Amount`, and a quoted name could lose its edges or keep
  its quote characters. This hit raw SQL and dbplyr tables alike. On
  databases that ignore case, such as duckdb, SQLite, and SQL Server,
  dbplyr tables now keep the case of their names. `ADLB.AVAL` used to
  come out as `adlb.aval`, without its column type and comment, and a
  pipeline did not connect when only some of its models went through
  sqlglot. Raw SQL still reports unquoted names in the case the database
  folds them to. Expressions on edges now spell names as the query does.
  ([\#17](https://github.com/tgerke/dplyneage/issues/17))

- The sqlglot engine describes a computed column by the step that
  computes it. Read back through another `SELECT` or a CTE, such a
  column used to be classed as `identity`, with its bare name as the
  expression. Filters, groupings, and sorts on a computed column now
  trace to the columns it was built from; they used to be skipped.

- Named windows trace on the sqlglot engine. `SUM(amount) OVER w`, with
  `w` defined in a `WINDOW` clause, traced to `amount` alone. The
  window’s partition and order columns were lost with no warning. Such a
  column now has the edges it would have with the window written inline,
  and its edge label still shows the name. dbplyr names a window that
  two expressions share on Postgres, MySQL, SQLite, and Spark. A grouped
  [`mutate()`](https://dplyr.tidyverse.org/reference/mutate.html) with
  two aggregates lost its grouping column there with
  `engine = "sqlglot"`, or when the default engine fell back to sqlglot.
  With `include_indirect = TRUE`, a window that no function uses no
  longer adds sort columns, and an alias in the `WINDOW` clause no
  longer appears as a column of the table.

- Filters in a `HAVING` clause keep their edges on the sqlglot engine.
  With `include_indirect = TRUE`, Oracle queries lost all of them, with
  no warning, whenever the column names were known. That includes every
  `summarise() |> filter()` pipeline that dbplyr renders for Oracle.
  Without a schema, recent versions of sqlglot rejected a query that
  selects a `USING` key and also names it in `HAVING`, and the query
  lost every edge. Also without a schema, a window function over an
  aggregate’s alias, such as `SUM(total) OVER ()`, now traces to the
  columns behind `total`. It used to point at a column `total` that the
  table does not have.

- A `USING` key read through `SELECT *` traces to the key column of both
  tables on the sqlglot engine. Unless the schema listed every table,
  its edges started at `*`, and a filter on the key was lost.

- `QUALIFY` columns are indirect sources on the sqlglot engine. With
  `include_indirect = TRUE`, a query such as
  `SELECT id FROM orders QUALIFY ROW_NUMBER() OVER (PARTITION BY region ORDER BY qty) = 1`
  now has `filter` edges from `region` and `qty`. Before, `region` was
  missing and `qty` was only a `sort` column. An output alias in the
  clause traces to the columns it is computed from.

- A selected column in `ORDER BY` is an indirect source on the sqlglot
  engine. With `include_indirect = TRUE`,
  `SELECT id, qty FROM orders ORDER BY qty` gave no `sort` edge from
  `qty` to `id` and no warning. The same was true of a sort by position,
  by an alias, or by a selected aggregate, and of any sort after a
  `UNION`. dbplyr pipelines lost these edges for
  [`arrange()`](https://dplyr.tidyverse.org/reference/arrange.html)
  after [`select()`](https://dplyr.tidyverse.org/reference/select.html),
  [`mutate()`](https://dplyr.tidyverse.org/reference/mutate.html), or
  [`summarise()`](https://dplyr.tidyverse.org/reference/summarise.html),
  with `engine = "sqlglot"` or when the default engine fell back to
  sqlglot. An alias can share its name with a column of the table, as in
  `SELECT id, price AS qty FROM orders ORDER BY qty`. Such a name means
  the alias when it stands alone. Inside an expression like `ABS(qty)`,
  it means the alias on BigQuery, ClickHouse, Databricks, Hive, Presto,
  Spark, and Trino, and the table’s column on the other dialects.

- Window functions trace to their grouping and ordering columns on the
  default engine: `.by` and
  [`group_by()`](https://dplyr.tidyverse.org/reference/group_by.html)
  columns,
  [`window_order()`](https://dbplyr.tidyverse.org/reference/window_order.html),
  ranking arguments, and `order_by =`. These created no edges before.
  With `include_indirect = TRUE`, the ordering columns also draw `sort`
  edges. ([\#5](https://github.com/tgerke/dplyneage/issues/5))

- The default dbplyr engine reports edges it used to drop. With
  `include_indirect = TRUE` these are the columns of a
  [`filter()`](https://dplyr.tidyverse.org/reference/filter.html) right
  after a left or inner join, which dbplyr 2.6 stores on the join, and
  those of a filter on the right-hand table of
  [`semi_join()`](https://dplyr.tidyverse.org/reference/filter-joins.html)
  or
  [`anti_join()`](https://dplyr.tidyverse.org/reference/filter-joins.html).
  With or without it, the ordering column is a source of an aggregate
  that has a
  [`window_frame()`](https://dbplyr.tidyverse.org/reference/window_order.html),
  and of a windowed `str_flatten()`.
  [`anyNA()`](https://rdrr.io/r/base/NA.html),
  [`cor()`](https://rdrr.io/r/stats/cor.html),
  [`cov()`](https://rdrr.io/r/stats/cor.html), and
  [`prod()`](https://rdrr.io/r/base/prod.html) classify as aggregations.

- [`arrange()`](https://dplyr.tidyverse.org/reference/arrange.html) by a
  computed or renamed column adds `sort` edges on the default dbplyr
  engine too. With `include_indirect = TRUE`,
  `mutate(total = price * qty) |> arrange(total)` gave none. After
  `mutate(price = cost)`, `arrange(price)` pointed at the old `price`.
  It now points at `cost`, which is what the SQL sorts by. A name inside
  an expression follows the rule given above for `ORDER BY`.

- The default dbplyr engine no longer reports sorts that dbplyr drops.
  An [`arrange()`](https://dplyr.tidyverse.org/reference/arrange.html)
  before a join, or before a verb that needs a subquery, does not order
  the result unless [`head()`](https://rdrr.io/r/utils/head.html) comes
  in between. dbplyr warns and leaves it out of the SQL, but with
  `include_indirect = TRUE` it still added `sort` edges.

- With `include_indirect = TRUE`, raw SQL inside
  [`filter()`](https://dplyr.tidyverse.org/reference/filter.html),
  [`group_by()`](https://dplyr.tidyverse.org/reference/group_by.html),
  [`arrange()`](https://dplyr.tidyverse.org/reference/arrange.html), or
  a join’s `sql_on` falls back to the sqlglot engine. The R engine
  cannot see the columns in an
  [`sql()`](https://dplyr.tidyverse.org/reference/sql.html) string and
  used to drop them with no warning.

- Three more SQL shapes trace correctly. A column of a `LATERAL`
  subquery or `CROSS APPLY` traces to what the subquery selects; it used
  to point at the correlation key. Indirect edges include the outer
  columns that a correlated subquery compares against. A filter on a set
  operation reaches every branch by position, whatever name each branch
  gives the column. Also, `unnest(tags) AS x` no longer stops a query
  from tracing when a schema is supplied.

- The `ORDER BY` inside `WITHIN GROUP`, which dbplyr writes for
  [`median()`](https://rdrr.io/r/stats/median.html) and
  [`quantile()`](https://rdrr.io/r/stats/quantile.html) on some
  databases, no longer counts as sorting the result.
  ([\#17](https://github.com/tgerke/dplyneage/issues/17))

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  no longer errors on
  [`copy_inline()`](https://dbplyr.tidyverse.org/reference/copy_inline.html)
  frames. Their columns have no source, because the values are written
  into the SQL.

- [`lineage_diff()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md)
  no longer reports a change made of `NA`s when one side has no edges.

- [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  no longer advances R’s random number generator, so exporting lineage
  cannot change results that depend on
  [`set.seed()`](https://rdrr.io/r/base/Random.html).

## dplyneage 0.3.1

CRAN release: 2026-09-16

First CRAN release. No user-facing behavior changed since 0.2.1; the
work here was packaging.

- dplyneage now declares `R (>= 4.1.0)`, which the examples have
  required since they started using the native pipe.

- The ducklake integration vignette moved to a website-only article.
  ducklake is not on CRAN, so shipping it as a vignette meant declaring
  a dependency CRAN cannot resolve. The article still builds on the
  pkgdown site, and nothing about ducklake support itself changed.

- Anything that starts Python (the sqlglot examples, the sqlglot tests,
  and the raw-SQL chunks in
  [`vignette("getting-started")`](https://tgerke.github.io/dplyneage/articles/getting-started.md))
  is now skipped when `NOT_CRAN` is unset. reticulate provisions its
  environment over the network on first use, and CRAN checks run
  offline.

- The copyright and license terms of the bundled React and React Flow
  JavaScript are recorded in `LICENSE.note`, and their copyright holders
  are named in `DESCRIPTION`.

## dplyneage 0.2.1

- The pure-R engine now handles both ways dbplyr stores select
  expressions. Under dbplyr 2.5.x, partial evaluation wraps computed
  expressions in quosures and leaves
  [`sql()`](https://dplyr.tidyverse.org/reference/sql.html) calls
  unevaluated, so edge labels picked up a leading `~` and raw-SQL
  columns were traced as if they had no sources instead of raising the
  classed error that triggers the sqlglot fallback. dbplyr 2.6.0 stores
  bare expressions with
  [`sql()`](https://dplyr.tidyverse.org/reference/sql.html) already
  evaluated, which is what the engine was written against. Both layouts
  now produce identical lineage.

- [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  widgets that initialize while their container is hidden (a non-active
  reveal.js slide, a hidden tabset panel) now wait for the container to
  gain nonzero dimensions before mounting React Flow. Mounting against a
  zero-size container pinned the viewport at minZoom, and no later fit,
  including the Controls fit button, could recover it, so widgets on
  non-first Quarto revealjs slides rendered as a dot in the corner. No
  host-page JavaScript is needed anymore to work around this.

- The widget’s htmlwidgets `resize` hook is now implemented: when the
  container changes size, the graph re-fits into the new frame.

- `lineage_flow(height = ...)` is respected when the widget initializes
  hidden; previously the binding overrode it with a 600px default
  because the not-yet-laid-out container measured zero.

## dplyneage 0.2.0

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  now gives a helpful error when passed a plain data frame, pointing to
  the
  [`dbplyr::memdb_frame()`](https://dbplyr.tidyverse.org/reference/memdb.html)
  / [`copy_to()`](https://dplyr.tidyverse.org/reference/copy_to.html)
  workaround instead of failing later with a misleading message about
  Python or SQL strings. The workaround is also documented in the README
  and on
  [`?extract_lineage`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md).

- New
  [`lineage_openlineage()`](https://tgerke.github.io/dplyneage/reference/lineage_openlineage.md)
  exports lineage as an OpenLineage `RunEvent` with `ColumnLineage`
  facets, the interchange format Marquez, DataHub, and OpenMetadata
  ingest, so dplyneage-extracted lineage can sit alongside lineage from
  dbt, Airflow, or Spark. Edge classifications map to OpenLineage
  transformation types, including `INDIRECT` subtypes for
  `include_indirect` edges.

- New
  [`lineage_mermaid()`](https://tgerke.github.io/dplyneage/reference/lineage_mermaid.md)
  exports lineage as a Mermaid flowchart: paste it into a
  ```` ```mermaid ```` fence and it renders natively on GitHub, in
  Quarto, and in most documentation tools, with no htmlwidget involved.
  Tables draw as colored subgraphs, non-identity edges carry their
  expression, and indirect edges draw dashed.

- The getting-started vignette now covers local data frames: plain-dplyr
  pipelines have no lazy query tree to trace, and
  [`dbplyr::memdb_frame()`](https://dbplyr.tidyverse.org/reference/memdb.html)
  (or any
  [`copy_to()`](https://dplyr.tidyverse.org/reference/copy_to.html)) is
  the one-line workaround that makes the identical pipeline traceable.

- New `include_indirect` argument for
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md):
  columns used in
  [`filter()`](https://dplyr.tidyverse.org/reference/filter.html)/`WHERE`,
  join conditions,
  [`group_by()`](https://dplyr.tidyverse.org/reference/group_by.html),
  and
  [`arrange()`](https://dplyr.tidyverse.org/reference/arrange.html)/`ORDER BY`
  (which shape the result without appearing in it) draw as dashed edges
  to each output column, classified by use (`"filter"`, `"join"`,
  `"group_by"`, `"sort"`). Impact analysis via
  [`lineage_upstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)/[`lineage_downstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)
  then sees them too: dropping a column used only in a
  [`filter()`](https://dplyr.tidyverse.org/reference/filter.html) still
  breaks the pipeline. Both engines support it, and multi-model
  pipelines stitch indirect edges across layers.

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  now stitches multi-model pipelines: pass a named list of lazy tables
  or SQL strings (one element per model) and any source table matching
  another element’s name links to that model’s node, so a
  bronze/silver/gold flow renders as one multi-hop DAG. Intermediate
  models draw as orange transform nodes, terminal models as green
  targets, and `metadata$models` records each model’s SQL and engine.

- Diagrams are laid out by a height-aware layered algorithm: each
  pipeline hop advances one column, nodes stack with spacing that
  accounts for their column count (tall tables no longer overlap), and
  layers are vertically centered.

- The ducklake vignette now ends with the stitched whole-lake diagram
  and a transitive
  [`lineage_upstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)
  impact query.

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  results are now classed `dplyneage_lineage` with a compact print
  method summarising engine, tables, output columns, and edge count.

- New
  [`lineage_edges()`](https://tgerke.github.io/dplyneage/reference/lineage_edges.md)
  and
  [`lineage_tables()`](https://tgerke.github.io/dplyneage/reference/lineage_tables.md)
  flatten a lineage object into plain data frames: one classified row
  per column edge, one row per table.

- Lineage edges are now classified as `identity`, `aggregation`, or
  `transformation` (mirroring OpenLineage’s transformation types) in
  both engines. Diagrams label non-identity edges with the column’s
  defining expression and animate aggregations automatically;
  [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  and
  [`lineage_graphml()`](https://tgerke.github.io/dplyneage/reference/lineage_graphml.md)
  carry the classification and expression on each edge.

- New
  [`lineage_diff()`](https://tgerke.github.io/dplyneage/reference/lineage_diff.md)
  compares two extractions and reports added/removed edges and columns:
  extract lineage on two branches and fail CI when column provenance
  changed.

- New
  [`lineage_upstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)
  and
  [`lineage_downstream()`](https://tgerke.github.io/dplyneage/reference/lineage_upstream.md)
  answer impact questions (“what feeds this column?” / “what does this
  column feed?”) by transitive traversal, without exporting to igraph
  first.

- reticulate has moved from Imports to Suggests: dbplyr pipelines are
  analyzed entirely in R, so Python tooling is now only installed by
  users who analyze raw SQL.
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  and
  [`has_sqlglot()`](https://tgerke.github.io/dplyneage/reference/has_sqlglot.md)
  explain the requirement when reticulate is missing.

- Schema-qualified tables keep their qualifier: `stg.orders` and
  `raw.orders` are now distinct nodes in both engines instead of merging
  into one `orders` node,
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)’s
  `schema` argument accepts qualified names
  (`list("stg.orders" = ...)`), and automatic schema harvesting looks
  qualified tables up correctly.

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  no longer lets a real table named `output` collide with the synthetic
  output node, and sources whose table cannot be determined (`NA` or
  empty names) now connect to the `unknown` node instead of producing
  dangling edges.

- The sqlglot engine now records each output column’s actual defining
  expression (previously it recorded the column name), matching the R
  engine.

- `metadata$table_count` is now `metadata$node_count`, since it counts
  all diagram nodes including the output node.

- The static SVG fallback in
  [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  escapes table labels before inserting them into HTML.

- [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  now routes each target column’s edges through its own vertical lane
  instead of bending every edge at the same midpoint, so parallel edges
  no longer draw on top of each other. Edges fanning into the same
  target column still merge into one lane on purpose. Lanes are
  fractions of the source-to-target span, so they hold up when nodes are
  dragged.

- New vignette `vignette("ducklake-lineage")` shows dplyneage working
  with [ducklake](https://github.com/tgerke/ducklake-r): lineage for
  lake pipelines, per-layer diagrams, and time-travel queries
  ([\#1](https://github.com/tgerke/dplyneage/issues/1)).

- New
  [`lineage_json()`](https://tgerke.github.io/dplyneage/reference/lineage_json.md)
  and
  [`lineage_graphml()`](https://tgerke.github.io/dplyneage/reference/lineage_graphml.md)
  export
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  results (or hand-built node/edge lists) to interchange formats: a
  clean JSON schema for scripting, CI diffs, and data catalogs, and
  column-level GraphML that loads directly into igraph, Gephi, or yEd
  for impact analysis.

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  now analyzes dbplyr lazy tables with a pure-R engine that walks the
  pipeline’s lazy query tree, no Python required. Column provenance is
  read directly from the tree, so joins (including suffix conflicts and
  coalesced full-join keys), aggregates, window expressions, and set
  operations resolve exactly.

- New `engine` argument for
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md):
  `"auto"` (the default) uses the R engine for lazy tables and falls
  back to sqlglot for SQL strings or constructs the R engine cannot
  trace, such as raw SQL injected with
  [`dbplyr::sql()`](https://dbplyr.tidyverse.org/reference/sql.html);
  `"r"` and `"sqlglot"` force a specific engine. Requires dbplyr \>=
  2.5.0 for the R engine.

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  results now record which engine ran in `metadata$engine`.

## dplyneage 0.1.0

First public release.

### Features

- [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  extracts column-level lineage from dplyr/dbplyr pipelines or raw SQL
  strings, powered by sqlglot’s lineage engine. Aliases, CTEs,
  subqueries, set operations (UNION), and multi-source computed columns
  (e.g. `COALESCE(a.x, b.x)`) all resolve to their true source columns.
- Schema-aware column attribution: when given a dbplyr lazy table,
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  automatically reads each referenced table’s columns from the database
  connection so unqualified columns are attributed to the correct table
  and `SELECT *` expands. For raw SQL, pass the new `schema` argument.
- [`lineage_flow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow.md)
  renders interactive React Flow diagrams with column-level edges,
  draggable table nodes, hover highlighting, and zoom/pan controls.
  Accepts
  [`extract_lineage()`](https://tgerke.github.io/dplyneage/reference/extract_lineage.md)
  output directly in a pipe.
- [`create_table_node()`](https://tgerke.github.io/dplyneage/reference/create_table_node.md)
  and
  [`create_column_edge()`](https://tgerke.github.io/dplyneage/reference/create_column_edge.md)
  for building lineage diagrams manually, plus
  [`lineage_example()`](https://tgerke.github.io/dplyneage/reference/lineage_example.md)
  as a built-in demo.
- Shiny bindings via
  [`lineage_flowOutput()`](https://tgerke.github.io/dplyneage/reference/lineage_flow-shiny.md)
  and
  [`renderLineageFlow()`](https://tgerke.github.io/dplyneage/reference/lineage_flow-shiny.md).
- Multiple SQL dialects supported via sqlglot (DuckDB default;
  PostgreSQL, MySQL, Snowflake, BigQuery, and more).
- Python dependencies are provisioned automatically through
  [`reticulate::py_require()`](https://rstudio.github.io/reticulate/reference/py_require.html),
  with no manual setup step. `install_sqlglot()` is deprecated and does
  nothing.

### Notes

- Works out of the box with any package that produces dbplyr lazy
  tables, including [ducklake](https://github.com/tgerke/ducklake-r).
- The React Flow JavaScript bundle ships pre-built with the package.
