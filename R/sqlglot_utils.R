#' Extract column lineage from a dplyr pipeline or SQL query
#'
#' `extract_lineage()` traces every output column of a query back to the
#' source table columns it was computed from. Pipe a lazy table straight
#' into it (dbplyr, dtplyr, duckplyr, or arrow), or pass a SQL string.
#' Aliases, CTEs, subqueries, set operations like `UNION`, and
#' multi-source expressions such as `COALESCE(a.x, b.x)` all resolve to
#' their true source columns.
#'
#' Which engine runs depends on the input. dbplyr lazy tables, dtplyr
#' `lazy_dt()` steps, and arrow queries are walked directly in R, no
#' Python required; each records a matching `dialect` in the metadata
#' (the connection's dialect, `"data.table"`, or `"arrow"`). SQL strings
#' are analyzed by [sqlglot](https://github.com/tobymao/sqlglot)'s
#' lineage engine via reticulate (a Suggests dependency: install
#' reticulate to enable it; sqlglot itself is provisioned
#' automatically). duckplyr frames also need sqlglot: their lazy tree
#' lives inside duckdb as an opaque relation, so it is rendered to
#' duckdb SQL and parsed. If a dbplyr pipeline uses a construct the R
#' walker cannot trace (e.g. raw SQL injected with `dbplyr::sql()`), it
#' falls back to sqlglot automatically; dtplyr and arrow pipelines
#' compile to data.table code and Acero plans rather than SQL, so an
#' untraceable construct there is an error instead.
#'
#' Every engine traces the same verbs. `select()`, `rename()`, and
#' `relocate()` draw identity edges to the new name and position.
#' `mutate()` and `transmute()` draw an edge from every column an
#' expression reads, whether the expression arrives through `across()`,
#' refers to a column defined earlier in the same call, overwrites its
#' own input, or runs per group with `.by`; `summarise()`, joins, set
#' operations, `distinct()`, and window functions resolve the same way,
#' since each walker reads the compiled form its backend produced rather
#' than the verbs. What a backend refuses fails before lineage runs:
#' `rowwise()` has no lazy method anywhere, dbplyr and dtplyr reject
#' `across(where(...))`, arrow rejects anonymous functions inside
#' `across()`, and duckplyr falls back to eager dplyr for grouped
#' `mutate()` and for functions it cannot translate (see
#' `vignette("getting-started")`).
#'
#' Source nodes take their names from the backend: table paths for
#' dbplyr, the `name` given to [dtplyr::lazy_dt()] (auto-named `_DT1`,
#' `_DT2`, ... otherwise, so passing `name` is worthwhile), and file
#' paths for duckplyr file readers and arrow datasets. In-memory
#' duckplyr frames and arrow tables carry no name of their own and get
#' placeholders (`df`, `df_1`, ... and `arrow_table`, `arrow_table_2`,
#' ...).
#'
#' Every engine traces select-list lineage by default: columns used only
#' in `filter()`, join conditions, or `arrange()` do not create lineage
#' edges. A window function's partition and ordering columns do: they sit
#' inside the expression's `OVER` clause, so `row_number()` under
#' `group_by(g)` and `window_order(d)` draws direct edges from both `g`
#' and `d`. That window rule belongs to the SQL backends; data.table and
#' Acero have no `OVER` clause, so on dtplyr and arrow pipelines a
#' windowed column's grouping keys stay indirect (`"group_by"`) instead
#' of becoming direct sources. Set `include_indirect = TRUE` to add the
#' rest as dashed edges: a column that only filters the result still
#' breaks the pipeline if it is dropped, so impact analysis usually
#' wants them. Indirect edges connect each filter/join/group/sort column
#' (window `ORDER BY` columns included) to every output column, since
#' these conditions shape the whole result, and are classified by how
#' the column is used (`"filter"`, `"join"`, `"group_by"`, `"sort"`).
#' [lineage_flow()] draws each such column as one edge into the table's
#' header.
#'
#' A named list stitches a multi-model pipeline into one graph. Each
#' element (lazy table or SQL string) is analyzed on its own, and any
#' source table whose name matches another element's name connects to that
#' model's node, so a bronze/silver/gold flow where each layer is
#' materialized under its model's name renders as a single multi-hop DAG,
#' with intermediate models drawn as orange transform nodes and terminal
#' models as green targets.
#'
#' @param sql A lazy table (a dbplyr `tbl_lazy`, a [dtplyr::lazy_dt()]
#'   pipeline, a duckplyr frame, or an arrow query, Table, or Dataset),
#'   a single SQL query string, or a named list of these (one element
#'   per pipeline model; see Details). Lazy inputs are analyzed directly
#'   from their query tree; the query text recorded in `metadata` comes
#'   from the backend ([dbplyr::sql_render()], dtplyr's generated
#'   data.table call, or the rewritten duckdb SQL for duckplyr; arrow
#'   plans have none). When a dbplyr table is handled by the sqlglot
#'   engine instead, table schemas come from its database connection, or
#'   from the column names the table carries when it has no database
#'   behind it. Plain data frames are not accepted: dplyr
#'   executes each verb on them immediately, leaving no query tree to
#'   read. Wrap the frame first: `dbplyr::tbl_lazy(df, name = "df")`
#'   builds a lazy table with no database at all, which is enough for
#'   lineage; `dtplyr::lazy_dt(df, name = "df")` and
#'   `duckplyr::as_duckdb_tibble(df)` do the same on those backends;
#'   [dbplyr::memdb_frame()] (or `copy_to(dbplyr::memdb(), df, name =
#'   "df")`) also makes the pipeline collectable. See
#'   `vignette("getting-started")`.
#' @param dialect SQL dialect the query is written in, e.g. `"duckdb"`,
#'   `"postgres"`, `"mysql"`, `"snowflake"`, `"bigquery"`. Any dialect
#'   sqlglot understands works here. The default `NULL` infers the
#'   dialect from a lazy table's database connection (falling back to
#'   `"duckdb"` for connections it does not recognize); SQL strings are
#'   parsed as `"duckdb"` unless a dialect is given. dtplyr and arrow
#'   pipelines have no SQL dialect and record the labels `"data.table"`
#'   and `"arrow"`; a value given here replaces that label in the
#'   metadata but changes nothing about the analysis.
#' @param schema Optional table schema used by the sqlglot engine to
#'   attribute unqualified columns to the right table and to expand
#'   `SELECT *`: a named list mapping table names to character vectors
#'   of column names, e.g. `list(orders = c("order_id", "amount"))`.
#'   Spell the names as the query does. A typed form also works, mapping
#'   column names to type strings
#'   (`list(orders = c(order_id = "INTEGER", amount = "DOUBLE"))`);
#'   the types then show as column tooltips, the same way a harvested
#'   database schema's do. Mainly relevant for SQL strings: the R
#'   walkers read exact provenance from the query tree, a dbplyr table
#'   that falls back to sqlglot harvests its schema automatically, and
#'   duckplyr frames harvest file-reader schemas themselves (entries
#'   given here win).
#' @param labels Optional human-readable column labels: a named list
#'   mapping node ids to named character vectors, e.g.
#'   `list(orders = c(amount = "Order amount in USD"))`. Node ids are
#'   base table names, pipeline model names, or `"output"` for a single
#'   query's result. Labels ride on the matching nodes, show in
#'   [lineage_flow()] tooltips, land in [lineage_json()], and become each
#'   schema-facet field's `description` in [lineage_openlineage()].
#'   Entries here win over the two automatic sources: `label` attributes
#'   on a local frame's columns (the haven/labelled convention), and
#'   column comments read from the table's live database connection
#'   (duckdb and postgres; other backends are skipped quietly).
#' @param show_sql If `TRUE`, print the query text being analyzed: the
#'   SQL a dbplyr pipeline generated, or dtplyr's data.table call.
#'   arrow pipelines have no query text to show. Default: `FALSE`.
#' @param engine Which lineage engine to use. `"auto"` (the default)
#'   picks by input: the native R walker for dbplyr (falling back to
#'   sqlglot for unsupported constructs), dtplyr, and arrow input, and
#'   sqlglot for SQL strings and duckplyr frames. `"r"` forces the
#'   native walker and errors on anything it cannot trace; duckplyr
#'   frames always refuse it, since their relation is only readable
#'   through SQL. `"sqlglot"` needs SQL, so it accepts SQL strings,
#'   dbplyr lazy tables (rendered first), and duckplyr frames.
#' @param include_indirect If `TRUE`, columns used in `filter()` (SQL
#'   `WHERE`, `HAVING`, and `QUALIFY`), join conditions, `group_by()`, and
#'   `arrange()`/`ORDER BY` also appear in the diagram, connected by dashed
#'   edges (see Details). Default: `FALSE`, matching most lineage tools.
#' @return A list with `nodes` and `edges` ready to pass to
#'   [lineage_flow()], plus `metadata` recording the dialect, the engine
#'   used, node/edge counts, and a `models` map holding each model's
#'   analyzed SQL, engine, and dialect (one entry, keyed by the output
#'   table, for a single query).
#' @seealso [lineage_flow()] to render the result;
#'   `vignette("getting-started")` for a tour from simple pipelines to
#'   CTEs and multi-source columns.
#' @export
#' @examplesIf identical(Sys.getenv("NOT_CRAN"), "true") && dplyneage::has_sqlglot()
#' # Raw SQL: qualified columns resolve on their own
#' extract_lineage("SELECT c.id, c.name FROM customers c") |>
#'   lineage_flow()
#'
#' # Supply a schema so unqualified columns attribute to the right table
#' # and SELECT * expands
#' extract_lineage(
#'   "SELECT c.name, order_date FROM customers c
#'    JOIN orders o ON c.id = o.customer_id",
#'   schema = list(
#'     customers = c("id", "name"),
#'     orders = c("customer_id", "order_date")
#'   )
#' )
#' @examplesIf requireNamespace("dplyr", quietly = TRUE) && requireNamespace("dbplyr", quietly = TRUE) && requireNamespace("duckdb", quietly = TRUE)
#' # dbplyr pipelines: pipe straight in; the pure-R engine reads exact
#' # provenance from the pipeline itself, no Python needed
#' library(dplyr)
#'
#' con <- DBI::dbConnect(duckdb::duckdb())
#' DBI::dbWriteTable(con, "customers", data.frame(id = 1, name = "a"))
#' DBI::dbWriteTable(con, "orders", data.frame(customer_id = 1, amount = 10))
#'
#' tbl(con, "customers") |>
#'   left_join(tbl(con, "orders"), by = c("id" = "customer_id")) |>
#'   group_by(id, name) |>
#'   summarise(total_spent = sum(amount, na.rm = TRUE), .groups = "drop") |>
#'   extract_lineage() |>
#'   lineage_flow()
#'
#' # Column labels ride along: database comments are read automatically,
#' # propagate to passthrough output columns, and a labels argument
#' # documents the computed ones. Hover a column in the diagram to see them.
#' invisible(DBI::dbExecute(
#'   con, "COMMENT ON COLUMN orders.customer_id IS 'Customer surrogate key'"
#' ))
#' tbl(con, "orders") |>
#'   group_by(customer_id) |>
#'   summarise(total = sum(amount, na.rm = TRUE)) |>
#'   extract_lineage(labels = list(output = c(total = "Total spent"))) |>
#'   lineage_flow()
#'
#' # Multi-model pipelines: name each step and pass a named list; source
#' # tables matching a model name stitch the layers into one DAG
#' silver <- tbl(con, "orders") |>
#'   group_by(customer_id) |>
#'   summarise(total_spent = sum(amount, na.rm = TRUE), .groups = "drop")
#' invisible(compute(silver, name = "silver", temporary = TRUE))
#' gold <- tbl(con, "silver") |>
#'   mutate(big_spender = total_spent > 100)
#'
#' extract_lineage(list(silver = silver, gold = gold)) |>
#'   lineage_flow()
#'
#' DBI::dbDisconnect(con)
extract_lineage <- function(sql, dialect = NULL, schema = NULL, labels = NULL,
                            show_sql = FALSE,
                            engine = c("auto", "sqlglot", "r"),
                            include_indirect = FALSE) {
  engine <- match.arg(engine)

  # A bare named list is a multi-model pipeline: each element is analyzed
  # on its own, then stitched into one graph by matching source tables to
  # model names
  if (is.list(sql) && !is.object(sql)) {
    return(extract_lineage_pipeline(
      sql, dialect, schema, labels, show_sql, engine, include_indirect
    ))
  }

  convert_lineage_to_graph(
    extract_lineage_data(
      sql, dialect, schema, labels, show_sql, engine, include_indirect
    )
  )
}

#' Run one query through the engine dispatch, returning lineage_data
#'
#' The single-query core of [extract_lineage()]: engine selection, R-engine
#' fallback, schema harvesting, and sqlglot extraction, without the final
#' conversion to a graph — so pipelines can stitch several results first.
#' @noRd
extract_lineage_data <- function(sql, dialect, schema, labels, show_sql, engine,
                                 include_indirect = FALSE) {
  kind <- lineage_input_kind(sql)
  schema <- normalize_schema_arg(schema)
  if (!kind %in% c("dbplyr", "sql")) {
    return(extract_lineage_data_native(
      kind, sql, dialect, schema, labels, show_sql, engine, include_indirect
    ))
  }
  labels <- normalize_labels(labels)
  is_lazy <- kind == "dbplyr"

  # Resolve dialect = NULL here rather than in extract_lineage() so each
  # model of a multi-model pipeline infers from its own connection
  if (is.null(dialect)) {
    dialect <- if (is_lazy) infer_dialect(dbplyr::remote_con(sql)) else "duckdb"
  }

  # Capture the connection while it is alive: the OpenLineage namespace
  # and column comments come from it, and nothing else about it survives
  # extraction. Column types ride along from whatever schema is in scope
  # when a branch returns — the user's, or the harvested one on the
  # sqlglot path (`schema` is passed at call time, after any harvest).
  con <- if (is_lazy) dbplyr::remote_con(sql) else NULL
  namespace <- if (is_lazy) infer_namespace(con) else NULL

  if (engine == "r") {
    if (!is_lazy) {
      stop(
        "engine = \"r\" walks a lazy query tree (dbplyr, dtplyr, or ",
        "arrow); SQL strings need the sqlglot engine.",
        call. = FALSE
      )
    }
    if (!r_engine_available()) {
      stop(
        "The pure-R lineage engine requires dbplyr (>= 2.5.0).",
        call. = FALSE
      )
    }
    lineage_data <- extract_lineage_from_tbl(sql, dialect, include_indirect)
    if (show_sql) {
      show_analyzed_sql(lineage_data$sql)
    }
    return(finalize_lineage_data(
      lineage_data,
      labels = labels, schema = schema, con = con,
      dialect = dialect, namespace = namespace
    ))
  }

  # Fast path: walk the lazy query tree in R, no Python needed. Falls
  # through to sqlglot if the query uses a construct the walker can't trace.
  if (engine == "auto" && is_lazy && r_engine_available()) {
    lineage_data <- tryCatch(
      extract_lineage_from_tbl(sql, dialect, include_indirect),
      dplyneage_unsupported_lineage = function(cnd) {
        if (!has_sqlglot()) {
          stop(
            conditionMessage(cnd),
            " The sqlglot engine can trace this query, but Python sqlglot ",
            "is not available.",
            call. = FALSE
          )
        }
        message("Falling back to the sqlglot engine: ", conditionMessage(cnd))
        NULL
      }
    )
    if (!is.null(lineage_data)) {
      if (show_sql) {
        show_analyzed_sql(lineage_data$sql)
      }
      return(finalize_lineage_data(
        lineage_data,
        labels = labels, schema = schema, con = con,
        dialect = dialect, namespace = namespace
      ))
    }
  }

  # sqlglot engine
  if (!has_sqlglot()) {
    if (!reticulate_available()) {
      stop(
        "Analyzing this input needs the sqlglot engine, which requires the ",
        "'reticulate' package. Install it with ",
        "install.packages(\"reticulate\"); sqlglot itself is then ",
        "provisioned automatically.",
        call. = FALSE
      )
    }
    stop(
      "Python package 'sqlglot' is required for lineage extraction.\n",
      "dplyneage requests it automatically via reticulate::py_require(); ",
      "if you manage your own Python environment, install sqlglot into it ",
      "(e.g. pip install '", sqlglot_requirement, "').",
      call. = FALSE
    )
  }

  # Convert dbplyr query to SQL if needed; the connection captured above
  # lets us harvest the table schemas for accurate column attribution, and
  # the query tree names the columns the connection cannot list
  known <- list()
  if (is_lazy) {
    known <- base_table_columns(sql, con)
    outputs <- colnames(sql)
    sql <- get_sql_from_dplyr(sql)
  }

  # Ensure we have a single character string
  if (!is.character(sql) || length(sql) != 1) {
    stop(
      "sql must be a character string, a dbplyr lazy table, or a named ",
      "list of them",
      call. = FALSE
    )
  }

  if (show_sql) {
    show_analyzed_sql(sql)
  }

  if (is.null(schema) && !is.null(con)) {
    schema <- harvest_schema(con, sql, dialect, known)
  }

  # Extract lineage using sqlglot. dbplyr tables know their exact names; in
  # a schema for raw SQL, letter case may not mean anything
  lineage_data <- extract_lineage_from_sql(
    sql, dialect, schema, include_indirect,
    exact_names = is_lazy
  )
  if (is_lazy) {
    lineage_data <- restore_name_case(
      lineage_data, outputs,
      c(known, lapply(schema, function(cols) names(cols) %||% cols))
    )
  }
  finalize_lineage_data(
    lineage_data,
    labels = labels, schema = schema, con = con,
    dialect = dialect, namespace = namespace
  )
}

#' Give names back the case dbplyr knows them in
#'
#' sqlglot compares names the way the database does, and on duckdb, SQLite,
#' and SQL Server that means lower-casing them all. Types, labels, and the
#' other models of a pipeline are matched by exact name, so `adlb.aval`
#' has to become `ADLB.AVAL` again.
#'
#' @param outputs The query's output columns
#' @param columns Column names of the base tables: a list of character
#'   vectors named by table
#' @noRd
restore_name_case <- function(lineage_data, outputs, columns) {
  restore <- function(name, known) {
    if (name %in% known) {
      return(name)
    }
    c(known[tolower(known) == tolower(name)], name)[[1]]
  }
  restore_source <- function(s) {
    s$table <- restore(s$table, names(columns))
    s$column_name <- restore(
      s$column_name,
      unlist(columns[names(columns) == s$table], use.names = FALSE)
    )
    s
  }
  lineage_data$columns <- lapply(lineage_data$columns, function(col) {
    col$output_name <- restore(col$output_name, outputs)
    col$sources <- lapply(col$sources, restore_source)
    col
  })
  lineage_data$indirect <- lapply(lineage_data$indirect, restore_source)
  lineage_data
}

#' Attach namespace, schema types, and merged labels to engine output
#'
#' The shared tail of every engine branch. `schema` is whatever is in
#' scope at the call site — the user's, or the harvested one on the
#' sqlglot path — and its types overwrite any the engine recorded.
#' Label precedence: the user's `labels =` beats database comments beats
#' engine-harvested attributes. `con` may be NULL (native engines have no
#' connection); comment harvesting no-ops then.
#' @noRd
finalize_lineage_data <- function(lineage_data, labels, schema, con,
                                  dialect, namespace) {
  if (!is.null(namespace)) {
    lineage_data$namespace <- namespace
  }
  types <- schema_types(schema)
  if (length(types) > 0) {
    lineage_data$column_types <- types
  }
  merged <- merge_label_maps(
    labels,
    harvest_all_column_labels(con, lineage_data$tables, dialect),
    lineage_data$column_labels %||% list()
  )
  if (length(merged) > 0) {
    lineage_data$column_labels <- merged
  }
  lineage_data
}

#' Print the query text being analyzed (the `show_sql = TRUE` output)
#' @noRd
show_analyzed_sql <- function(sql, what = "SQL") {
  if (is.null(sql)) {
    cat("No query text is recorded for this engine.\n\n")
    return(invisible(NULL))
  }
  cat("Analyzing ", what, ":\n", sep = "")
  cat(sql, "\n\n")
}

#' Get the SQL string from a dplyr query
#'
#' Converts a dbplyr lazy table to SQL string using sql_render
#'
#' @param query A dbplyr lazy table (tbl_lazy)
#' @return Character string containing SQL query
#' @keywords internal
get_sql_from_dplyr <- function(query) {
  if (!inherits(query, "tbl_lazy")) {
    stop("query must be a dbplyr lazy table (tbl_lazy)", call. = FALSE)
  }

  if (!requireNamespace("dbplyr", quietly = TRUE)) {
    stop(
      "Package 'dbplyr' is required to extract lineage from a lazy table.",
      call. = FALSE
    )
  }

  # Get SQL from dbplyr
  sql_obj <- dbplyr::sql_render(query)

  # Convert to character
  as.character(sql_obj)
}

# Connection classes of the common DBI drivers (including the odbc
# subclasses and dbplyr's simulate_*() connections, which share class
# names with the real drivers) mapped to sqlglot dialect names
dialect_by_class <- c(
  duckdb_connection = "duckdb",
  PqConnection = "postgres",
  PostgreSQLConnection = "postgres",
  RedshiftConnection = "redshift",
  MariaDBConnection = "mysql",
  MySQLConnection = "mysql",
  SQLiteConnection = "sqlite",
  BigQueryConnection = "bigquery",
  Snowflake = "snowflake",
  `Microsoft SQL Server` = "tsql",
  Oracle = "oracle",
  OraConnection = "oracle",
  Teradata = "teradata",
  `Spark SQL` = "spark",
  Hive = "hive",
  PrestoConnection = "presto",
  TrinoConnection = "trino"
)

#' Infer the sqlglot dialect a DBI connection speaks
#'
#' Unrecognized connections fall back to "duckdb", the historical
#' default.
#'
#' @param con A DBI connection
#' @return A sqlglot dialect string
#' @noRd
infer_dialect <- function(con) {
  hit <- intersect(class(con), names(dialect_by_class))
  if (length(hit) == 0) "duckdb" else unname(dialect_by_class[[hit[[1]]]])
}

#' Infer an OpenLineage dataset namespace for a DBI connection
#'
#' Follows the OpenLineage naming conventions where they exist
#' (postgres://host:port, mysql://host:port, ...). duckdb and sqlite have
#' no official entry, so file-backed databases get "<scheme>:<path>" and
#' in-memory ones the bare scheme. Returns NULL when nothing can be
#' inferred: simulated connections, unrecognized drivers, or drivers
#' whose dbGetInfo() lacks the fields the scheme needs.
#'
#' @param con A DBI connection
#' @return A namespace string, or NULL
#' @noRd
infer_namespace <- function(con) {
  # dbplyr's simulate_*() connections share driver classes with the real
  # drivers but hold no connection info
  if (inherits(con, "TestConnection")) {
    return(NULL)
  }
  hit <- intersect(class(con), names(dialect_by_class))
  if (length(hit) == 0) {
    return(NULL)
  }
  info <- tryCatch(DBI::dbGetInfo(con), error = function(e) NULL)
  ol_namespace_from_info(unname(dialect_by_class[[hit[[1]]]]), info)
}

#' Format an OpenLineage namespace from a dialect and dbGetInfo() fields
#' @noRd
ol_namespace_from_info <- function(dialect, info) {
  field <- function(name) {
    v <- info[[name]]
    if (is.null(v) || length(v) != 1 || is.na(v) || !nzchar(as.character(v))) {
      return(NULL)
    }
    as.character(v)
  }
  host_port <- function(scheme, host = field("host")) {
    port <- field("port")
    if (is.null(host) || !nzchar(host) || is.null(port)) {
      return(NULL)
    }
    paste0(scheme, "://", host, ":", port)
  }
  local_db <- function(scheme) {
    dbname <- field("dbname")
    if (is.null(dbname) || identical(dbname, ":memory:")) {
      return(scheme)
    }
    paste0(scheme, ":", dbname)
  }

  switch(
    dialect,
    postgres = host_port("postgres"),
    mysql = host_port("mysql"),
    tsql = host_port("mssql"),
    trino = host_port("trino"),
    redshift = host_port(
      "redshift",
      host = sub("\\.redshift\\.amazonaws\\.com$", "", field("host") %||% "")
    ),
    duckdb = local_db("duckdb"),
    sqlite = local_db("sqlite"),
    bigquery = "bigquery",
    snowflake = {
      server <- field("servername") %||% field("host")
      if (is.null(server)) {
        NULL
      } else {
        paste0(
          "snowflake://",
          sub("\\.snowflakecomputing\\.com$", "", server)
        )
      }
    },
    NULL
  )
}

#' Harvest table schemas from a database connection
#'
#' Lists the columns of each base table referenced by the query so sqlglot
#' can resolve unqualified columns and expand `*`, with their database
#' types when a zero-row probe query can report them. A table the
#' connection cannot list takes its columns from `known`. Returns NULL if
#' the schema cannot be determined (lineage extraction still works, with
#' reduced attribution accuracy).
#'
#' @param con A DBI connection
#' @param sql SQL query string
#' @param dialect SQL dialect
#' @param known Column names the dbplyr query already holds: a list of
#'   character vectors named by table
#' @return Named list mapping table names to named lists of column types
#'   (or bare character vectors of columns when types are unavailable),
#'   or NULL
#' @keywords internal
harvest_schema <- function(con, sql, dialect = "duckdb", known = list()) {
  if (is.null(con) || !requireNamespace("DBI", quietly = TRUE)) {
    return(NULL)
  }

  tables <- tryCatch(
    lineage_module()$list_tables(sql, dialect = dialect),
    error = function(e) NULL
  )
  if (length(tables) == 0) {
    return(NULL)
  }

  schema <- list()
  for (tbl in tables) {
    # Qualified names (schema.table) need a DBI::Id lookup, not a bare string
    parts <- strsplit(tbl$name, ".", fixed = TRUE)[[1]]
    ref <- if (length(parts) > 1) DBI::Id(parts) else tbl$name
    fields <- tryCatch(
      harvest_column_types(con, ref),
      error = function(e) NULL
    )
    if (is.null(fields)) {
      fields <- tryCatch(
        DBI::dbListFields(con, ref),
        error = function(e) NULL
      )
    }
    if (!is.null(fields)) {
      schema[[tbl$name]] <- fields
    }
  }

  # A table stays unknown when its name does not settle its columns
  # (dbplyr calls every unnamed table "df"), or when adding it would mix
  # qualified and bare names, which makes sqlglot drop the whole schema
  for (tbl in tables) {
    if (tbl$name %in% names(schema)) next
    columns <- unique(unname(known[names(known) == tbl$name]))
    parts <- strsplit(c(tbl$name, names(schema)), ".", fixed = TRUE)
    if (length(columns) == 1 && length(unique(lengths(parts))) == 1) {
      schema[[tbl$name]] <- columns[[1]]
    }
  }

  if (length(schema) == 0) NULL else schema
}

#' The typed entries of a schema, as {table: named chr of col -> type}
#'
#' A schema maps tables to either bare column vectors or named col ->
#' type entries (user-supplied or harvested); only the latter carry
#' types worth propagating.
#' @noRd
schema_types <- function(schema) {
  if (is.null(schema)) {
    return(list())
  }
  types <- list()
  for (tbl in names(schema)) {
    cols <- schema[[tbl]]
    if (is.list(cols)) {
      cols <- unlist(cols)
    }
    nms <- names(cols)
    if (is.null(nms) || any(!nzchar(nms))) next
    types[[tbl]] <- stats::setNames(as.character(cols), nms)
  }
  types
}

#' One node's entries of a {table: named chr} map (types or labels),
#' when the extraction captured any
#' @noRd
spec_types <- function(column_types, table, columns) {
  types <- column_types[[table]]
  if (is.null(types)) {
    return(NULL)
  }
  hit <- types[intersect(as.character(columns), names(types))]
  if (length(hit) == 0) NULL else hit
}

#' Make schema= entries survive the trip to Python
#'
#' reticulate converts a named character vector to a bare Python list,
#' dropping the names: a typed entry like `c(oid = "BIGINT")` would
#' arrive as a table whose only column is literally named "BIGINT",
#' and every reference in the query would fail to bind (empty
#' sources). Named lists convert to dicts, so typed entries are
#' re-wrapped; bare column-name vectors pass through untouched.
#' @noRd
normalize_schema_arg <- function(schema) {
  if (is.null(schema)) {
    return(NULL)
  }
  lapply(schema, function(cols) {
    if (
      is.atomic(cols) && !is.null(names(cols)) && all(nzchar(names(cols)))
    ) {
      as.list(cols)
    } else {
      cols
    }
  })
}

#' Validate and normalize labels= to {table: named chr of col -> label}
#' @noRd
normalize_labels <- function(labels) {
  if (is.null(labels)) {
    return(list())
  }
  bad <- !is.list(labels) || is.null(names(labels)) ||
    any(!nzchar(names(labels)))
  if (!bad) {
    bad <- !all(vapply(labels, function(x) {
      x <- unlist(x)
      is.character(x) && length(x) > 0 && !is.null(names(x)) &&
        all(nzchar(names(x)))
    }, logical(1)))
  }
  if (bad) {
    stop(
      "labels must be a named list mapping tables to named character ",
      "vectors of column labels, e.g. ",
      "list(orders = c(amount = \"Order amount in USD\")).",
      call. = FALSE
    )
  }
  lapply(labels, function(x) {
    x <- unlist(x)
    x[!is.na(x) & nzchar(x)]
  })
}

#' Merge {table: named chr} maps; earlier maps win per column
#' @noRd
merge_label_maps <- function(...) {
  out <- list()
  for (m in list(...)) {
    for (tbl in names(m)) {
      new_cols <- setdiff(names(m[[tbl]]), names(out[[tbl]]))
      out[[tbl]] <- c(out[[tbl]], m[[tbl]][new_cols])
    }
  }
  out
}

#' Column names and types from a zero-row probe of one table
#' @noRd
harvest_column_types <- function(con, ref) {
  res <- DBI::dbSendQuery(
    con,
    paste0("SELECT * FROM ", DBI::dbQuoteIdentifier(con, ref), " WHERE 1 = 0")
  )
  on.exit(DBI::dbClearResult(res))
  info <- DBI::dbColumnInfo(res)
  if (!is.data.frame(info) || nrow(info) == 0 ||
    !all(c("name", "type") %in% names(info))) {
    return(NULL)
  }
  # Some drivers (RPostgres) expose the database type as .typname; the
  # DBI-standard type column holds the R type
  type <- if (".typname" %in% names(info)) info$.typname else info$type
  stats::setNames(as.list(as.character(type)), info$name)
}

#' Column comments of one table, as a named chr of col -> comment
#'
#' Comment catalogs are per-backend, so this dispatches on the dialect
#' string; dialects without one (sqlite, and anything unlisted) return
#' NULL. Errors are the caller's to swallow.
#' @noRd
harvest_column_labels <- function(con, table, dialect) {
  parts <- strsplit(table, ".", fixed = TRUE)[[1]]
  sql <- switch(
    dialect,
    duckdb = {
      # An unqualified name filters on current_schema() so same-named
      # tables in other schemas don't bleed in
      schema_filter <- if (length(parts) > 1) {
        DBI::dbQuoteString(con, parts[[length(parts) - 1]])
      } else {
        "current_schema()"
      }
      paste0(
        "SELECT column_name, comment FROM duckdb_columns() ",
        "WHERE table_name = ",
        DBI::dbQuoteString(con, parts[[length(parts)]]),
        " AND schema_name = ", schema_filter
      )
    },
    postgres = ,
    redshift = paste0(
      # The quoted-identifier-as-regclass literal resolves search_path
      # and schema qualification the same way the query itself would
      "SELECT a.attname AS column_name, ",
      "pg_catalog.col_description(a.attrelid, a.attnum) AS comment ",
      "FROM pg_catalog.pg_attribute a WHERE a.attrelid = ",
      DBI::dbQuoteString(con, as.character(DBI::dbQuoteIdentifier(
        con,
        if (length(parts) > 1) DBI::Id(parts) else table
      ))),
      "::regclass AND a.attnum > 0 AND NOT a.attisdropped"
    ),
    NULL
  )
  if (is.null(sql)) {
    return(NULL)
  }
  res <- DBI::dbGetQuery(con, sql)
  keep <- !is.na(res$comment) & nzchar(res$comment)
  if (!any(keep)) {
    return(NULL)
  }
  stats::setNames(as.character(res$comment[keep]), res$column_name[keep])
}

#' Column comments for every base table of an extraction
#'
#' Returns {table: named chr of col -> comment}, shaped like
#' column_types. Failures stay silent — lineage never breaks because a
#' comment catalog was unreachable — and dbplyr's simulate_*()
#' connections are skipped like infer_namespace() skips them.
#' @noRd
harvest_all_column_labels <- function(con, tables, dialect) {
  if (is.null(con) || inherits(con, "TestConnection") ||
    !requireNamespace("DBI", quietly = TRUE)) {
    return(list())
  }
  out <- list()
  for (tbl in tables %||% list()) {
    labs <- tryCatch(
      harvest_column_labels(con, tbl$name, dialect),
      error = function(e) NULL
    )
    if (length(labs) > 0) {
      out[[tbl$name]] <- labs
    }
  }
  out
}

#' Extract lineage from SQL using sqlglot
#'
#' Internal function that calls the bundled Python module (built on
#' sqlglot.lineage) to parse SQL and trace each output column to its
#' source columns.
#'
#' @param sql SQL query string
#' @param dialect SQL dialect
#' @param schema Optional named list mapping table names to column vectors
#' @param include_indirect Also collect filter/join/group/sort columns?
#' @param exact_names Take a name in `schema` as it stands when the query
#'   does not show whether it needs quotes? Otherwise it is folded the way
#'   the database folds bare names.
#' @return List containing tables, columns, sql, and dialect
#' @keywords internal
extract_lineage_from_sql <- function(sql, dialect = "duckdb", schema = NULL,
                                     include_indirect = FALSE,
                                     exact_names = FALSE) {
  result <- tryCatch(
    lineage_module()$extract_lineage(
      sql,
      dialect = dialect, schema = schema, include_indirect = include_indirect,
      exact_names = exact_names
    ),
    error = function(e) {
      stop(
        "Failed to extract lineage from SQL.\n",
        "SQL: ", sql, "\n",
        "Error: ", conditionMessage(e),
        call. = FALSE
      )
    }
  )

  # Surface anything the Python layer could not trace as R warnings
  for (w in result$warnings) {
    warning(w, call. = FALSE)
  }

  out <- list(
    tables = result$tables,
    columns = result$columns,
    sql = sql,
    dialect = dialect
  )
  if (include_indirect) {
    out$indirect <- result$indirect
  }
  out
}

#' Convert lineage data to a graph structure
#'
#' Converts lineage information to nodes and edges for visualization
#'
#' @param lineage_data Processed lineage data
#' @return List with nodes and edges
#' @keywords internal
convert_lineage_to_graph <- function(lineage_data) {
  columns <- lineage_data$columns
  indirect <- lineage_data$indirect %||% list()

  # Group source columns by table; indirect sources (filter/join/group/
  # sort columns) join their table's node like any other column
  tables_with_columns <- list()
  add_table_column <- function(source) {
    table_name <- source_table_name(source)
    if (!table_name %in% names(tables_with_columns)) {
      tables_with_columns[[table_name]] <<- list()
    }
    if (!source$column_name %in% tables_with_columns[[table_name]]) {
      tables_with_columns[[table_name]] <<- c(
        tables_with_columns[[table_name]],
        source$column_name
      )
    }
  }
  for (col in columns) {
    for (source in col$sources) {
      add_table_column(source)
    }
  }
  for (source in indirect) {
    add_table_column(source)
  }

  source_tables <- names(tables_with_columns)

  # The synthetic output node must not collide with a real table name
  output_table <- "output"
  while (output_table %in% source_tables) {
    output_table <- paste0(output_table, "_")
  }

  output_columns <- unique(vapply(
    columns,
    function(col) col$output_name,
    character(1)
  ))

  # Node specs: sources in layer 0, output in layer 1
  specs <- lapply(source_tables, function(table_name) {
    columns <- unlist(tables_with_columns[[table_name]])
    list(
      id = table_name,
      columns = columns,
      type = "source",
      layer = 0L,
      types = spec_types(lineage_data$column_types %||% list(), table_name, columns),
      labels = spec_types(
        lineage_data$column_labels %||% list(), table_name, columns
      )
    )
  })
  if (length(output_columns) > 0) {
    # A labels= entry keyed by the output table documents computed
    # columns the identity-edge propagation can't reach
    specs[[length(specs) + 1]] <- list(
      id = output_table,
      columns = output_columns,
      type = "target",
      layer = 1L,
      labels = spec_types(
        lineage_data$column_labels %||% list(), output_table, output_columns
      )
    )
  }
  nodes <- build_layout_nodes(specs)

  # Create edges based on column lineage
  edges <- list()
  edge_keys <- character()
  for (col in columns) {
    for (source in col$sources) {
      edges[[length(edges) + 1]] <- lineage_edge_for(col, source, output_table)
      edge_keys <- c(edge_keys, paste0(
        source_table_name(source), ".", source$column_name,
        "->", col$output_name
      ))
    }
  }

  # Indirect columns shape the whole result, so each connects to every
  # output column — dashed, and skipped where a direct edge already
  # exists. A pair reached through several kinds keeps one edge
  # recording all of them
  indirect_at <- integer()
  for (source in indirect) {
    for (output_column in output_columns) {
      key <- paste0(
        source_table_name(source), ".", source$column_name,
        "->", output_column
      )
      if (key %in% edge_keys) next
      at <- indirect_at[key]
      if (!is.na(at)) {
        edges[[at]] <- add_indirect_kind(edges[[at]], source$kind)
        next
      }
      edges[[length(edges) + 1]] <-
        indirect_edge_for(source, output_table, output_column)
      indirect_at[[key]] <- length(edges)
    }
  }

  # Metadata takes the same shape as multi-model pipelines: a one-entry
  # models map keyed by the output table, so consumers of the committed
  # JSON artifact read per-model SQL one way for both
  engine <- if (is.null(lineage_data$engine)) "sqlglot" else lineage_data$engine
  # Only when captured: a NULL entry would serialize to JSON as {}. sql
  # can be NULL for engines whose pipelines have no query text (arrow)
  model <- list()
  if (!is.null(lineage_data$sql)) {
    model$sql <- lineage_data$sql
  }
  model$engine <- engine
  if (!is.null(lineage_data$dialect)) {
    model$dialect <- lineage_data$dialect
  }
  if (!is.null(lineage_data$namespace)) {
    model$namespace <- lineage_data$namespace
  }
  models <- list(model)
  names(models) <- output_table

  nodes <- propagate_column_metadata(nodes, edges)
  edges <- dedupe_edge_labels(edges)

  structure(
    list(
      nodes = nodes,
      edges = edges,
      metadata = list(
        dialect = lineage_data$dialect,
        engine = engine,
        models = models,
        node_count = length(nodes),
        edge_count = length(edges)
      )
    ),
    class = "dplyneage_lineage"
  )
}

# Edge labels stay readable; the full expression is kept in edge$data
#' @noRd
truncate_label <- function(x, max = 40) {
  if (nchar(x) > max) paste0(substr(x, 1, max - 1), "\u2026") else x
}

# Sources with no usable table name (NULL, NA, empty) group under "unknown"
#' @noRd
source_table_name <- function(source) {
  table <- source$table
  if (is.null(table) || length(table) != 1 || is.na(table) || !nzchar(table)) {
    return("unknown")
  }
  table
}
