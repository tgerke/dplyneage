# End-to-end tests: dplyr pipeline -> dbplyr SQL -> sqlglot lineage,
# including automatic schema harvesting from the DuckDB connection

local_duckdb <- function(env = parent.frame()) {
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE), envir = env)

  DBI::dbWriteTable(con, "customers", data.frame(
    customer_id = 1:3,
    first_name = c("Alice", "Bob", "Cleo"),
    email = c("a@x.com", "b@x.com", "c@x.com"),
    stringsAsFactors = FALSE
  ))
  DBI::dbWriteTable(con, "orders", data.frame(
    order_id = 1:6,
    customer_id = rep(1:3, 2),
    amount = c(10, 20, 30, 40, 50, 60),
    order_date = 1:6
  ))
  con
}

skip_if_no_db_stack <- function() {
  skip_if_no_sqlglot()
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("DBI")
  testthat::skip_if_not_installed("withr")
}

test_that("a joined + summarised pipeline yields correct column lineage", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  query <- dplyr::tbl(con, "customers") |>
    dplyr::left_join(dplyr::tbl(con, "orders"), by = "customer_id") |>
    dplyr::group_by(customer_id, first_name) |>
    dplyr::summarise(
      total_spent = sum(amount, na.rm = TRUE),
      first_order = min(order_date, na.rm = TRUE),
      .groups = "drop"
    )

  lineage <- extract_lineage(query)

  # Schema harvested from the connection attributes each column to the
  # correct base table even where dbplyr leaves columns unqualified
  expect_edges(lineage, c(
    "customers.customer_id -> customer_id",
    "customers.first_name -> first_name",
    "orders.amount -> total_spent",
    "orders.order_date -> first_order"
  ))
  expect_identical(node_ids(lineage), c("customers", "orders", "output"))
})

test_that("renamed columns trace back to their origins", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  query <- dplyr::tbl(con, "customers") |>
    dplyr::select(id = customer_id, contact = email)

  lineage <- extract_lineage(query)

  expect_edges(lineage, c(
    "customers.customer_id -> id",
    "customers.email -> contact"
  ))
})

test_that("an explicit schema overrides harvesting", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  query <- dplyr::tbl(con, "customers") |>
    dplyr::select(customer_id)

  lineage <- extract_lineage(
    query,
    schema = list(customers = c("customer_id", "first_name", "email"))
  )

  expect_edges(lineage, "customers.customer_id -> customer_id")
})

test_that("the R and sqlglot engines agree on real pipelines", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  queries <- list(
    joined_summarised = dplyr::tbl(con, "customers") |>
      dplyr::left_join(dplyr::tbl(con, "orders"), by = "customer_id") |>
      dplyr::group_by(customer_id, first_name) |>
      dplyr::summarise(
        total_spent = sum(amount, na.rm = TRUE),
        first_order = min(order_date, na.rm = TRUE),
        .groups = "drop"
      ),
    renamed = dplyr::tbl(con, "customers") |>
      dplyr::select(id = customer_id, contact = email),
    chained_mutate = dplyr::tbl(con, "orders") |>
      dplyr::transmute(subtotal = amount + order_id) |>
      dplyr::mutate(total = subtotal * 2),
    unioned = dplyr::union_all(
      dplyr::transmute(dplyr::tbl(con, "customers"), id = customer_id),
      dplyr::transmute(dplyr::tbl(con, "orders"), id = order_id)
    )
  )

  # Kinds are compared too: the sqlglot engine classifies through the
  # nested selects dbplyr renders for chained verbs
  for (nm in names(queries)) {
    r_lineage <- extract_lineage(queries[[nm]], engine = "r")
    sqlglot_lineage <- extract_lineage(queries[[nm]], engine = "sqlglot")
    expect_identical(
      edge_kind_set(r_lineage), edge_kind_set(sqlglot_lineage),
      label = nm
    )
    expect_identical(node_ids(r_lineage), node_ids(sqlglot_lineage), label = nm)
  }
})

test_that("the engines agree on window functions with include_indirect", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  # Includes dbplyr's nested-select shapes: the sqlglot engine resolves
  # clauses on a derived table back to the base columns behind them.
  # Transformation kinds are not compared: sqlglot classifies from
  # rendered SQL (LAG and cumulative SUM are AggFunc there) while the R
  # engine classifies from the dplyr verb.
  queries <- list(
    filter_on_derived = dplyr::tbl(con, "orders") |>
      dplyr::mutate(bumped = amount + 1) |>
      dplyr::filter(bumped > 5),
    group_on_derived = dplyr::tbl(con, "orders") |>
      dplyr::mutate(bucket = amount > 5) |>
      dplyr::group_by(bucket) |>
      dplyr::summarise(
        n = dplyr::n(),
        first = min(order_id, na.rm = TRUE),
        .groups = "drop"
      ),
    windowed = dplyr::tbl(con, "orders") |>
      dplyr::group_by(customer_id) |>
      dbplyr::window_order(order_date) |>
      dplyr::transmute(
        rn = dplyr::row_number(),
        total = sum(amount, na.rm = TRUE)
      ),
    filtered_window = dplyr::tbl(con, "orders") |>
      dplyr::filter(amount > 10) |>
      dplyr::group_by(customer_id) |>
      dbplyr::window_order(order_date) |>
      dplyr::transmute(rn = dplyr::row_number()),
    desc_lag = dplyr::tbl(con, "orders") |>
      dplyr::group_by(customer_id) |>
      dbplyr::window_order(dplyr::desc(order_date)) |>
      dplyr::mutate(prev = dplyr::lag(amount)),
    ungrouped_cumsum = dplyr::tbl(con, "orders") |>
      dbplyr::window_order(order_date) |>
      dplyr::transmute(cum = cumsum(amount)),
    no_window_control = dplyr::tbl(con, "orders") |>
      dplyr::group_by(customer_id) |>
      dplyr::mutate(bumped = amount + 1)
  )

  for (nm in names(queries)) {
    r_lineage <- extract_lineage(
      queries[[nm]],
      engine = "r", include_indirect = TRUE
    )
    sqlglot_lineage <- extract_lineage(
      queries[[nm]],
      engine = "sqlglot", include_indirect = TRUE
    )
    expect_identical(edge_set(r_lineage), edge_set(sqlglot_lineage), label = nm)
    expect_identical(node_ids(r_lineage), node_ids(sqlglot_lineage), label = nm)
  }
})

test_that("WITHIN GROUP ordered-set aggregates add no sort edges", {
  skip_if_no_sqlglot()
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  # On postgres-style dialects median() renders as
  # PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY amount); that ORDER BY is
  # an argument of the aggregate, not a result ordering (#17)
  query <- dbplyr::lazy_frame(
    customer_id = 1L, amount = 1.5,
    con = dbplyr::simulate_postgres(), .name = "orders"
  ) |>
    dplyr::group_by(customer_id) |>
    dplyr::summarise(med = median(amount, na.rm = TRUE))

  sql <- as.character(dbplyr::remote_query(query))
  expect_match(sql, "WITHIN GROUP", fixed = TRUE)

  sqlglot_lineage <- extract_lineage(
    sql,
    dialect = "postgres",
    schema = list(orders = c("customer_id", "amount")),
    include_indirect = TRUE
  )
  expect_edges(sqlglot_lineage, c(
    "orders.customer_id -> customer_id",
    "orders.amount -> med",
    "orders.customer_id -> med"
  ))

  r_lineage <- extract_lineage(query, engine = "r", include_indirect = TRUE)
  expect_identical(edge_set(sqlglot_lineage), edge_set(r_lineage))
})

test_that("the sqlglot path harvests column types from the connection", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  lineage <- dplyr::tbl(con, "orders") |>
    dplyr::group_by(customer_id) |>
    dplyr::summarise(total = sum(amount, na.rm = TRUE)) |>
    extract_lineage(engine = "sqlglot")

  orders <- Filter(function(n) n$id == "orders", lineage$nodes)[[1]]
  types <- orders$data$columnTypes
  # dbColumnInfo() reports duckdb types at R-type granularity
  expect_identical(types$amount, "numeric")
  expect_identical(types$customer_id, "integer")

  event <- jsonlite::fromJSON(
    lineage_openlineage(lineage, run_id = "x", event_time = "t"),
    simplifyVector = FALSE
  )
  fields <- event$inputs[[1]]$facets$schema$fields
  by_name <- stats::setNames(
    fields,
    vapply(fields, `[[`, character(1), "name")
  )
  expect_identical(by_name$amount$type, "numeric")
})

test_that("schema-qualified duckdb tables trace identically in both engines", {
  skip_if_no_db_stack()
  con <- local_duckdb()
  DBI::dbExecute(con, "CREATE SCHEMA stg")
  DBI::dbExecute(con, "CREATE TABLE stg.orders AS SELECT * FROM orders")

  query <- dplyr::tbl(con, DBI::Id("stg", "orders")) |>
    dplyr::select(order_id, amount)

  r_lineage <- extract_lineage(query, engine = "r")
  expect_edges(r_lineage, c(
    "stg.orders.order_id -> order_id",
    "stg.orders.amount -> amount"
  ))

  # The sqlglot path harvests the qualified table's schema via DBI::Id
  sqlglot_lineage <- extract_lineage(query, engine = "sqlglot")
  expect_identical(edge_set(sqlglot_lineage), edge_set(r_lineage))
  expect_identical(node_ids(sqlglot_lineage), node_ids(r_lineage))
})

test_that("engine = 'auto' takes the R fast path for lazy tables", {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("DBI")
  testthat::skip_if_not_installed("withr")
  con <- local_duckdb()

  lineage <- dplyr::tbl(con, "customers") |>
    dplyr::select(customer_id) |>
    extract_lineage()

  expect_identical(lineage$metadata$engine, "r")
  expect_edges(lineage, "customers.customer_id -> customer_id")
})

test_that("unsupported constructs fall back to sqlglot with a message", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  query <- dplyr::tbl(con, "orders") |>
    dplyr::transmute(order_id, bumped = dbplyr::sql("amount + 1"))

  expect_message(
    lineage <- extract_lineage(query),
    "Falling back to the sqlglot engine"
  )
  expect_identical(lineage$metadata$engine, "sqlglot")
  expect_edges(lineage, c(
    "orders.order_id -> order_id",
    "orders.amount -> bumped"
  ))
})

test_that("extract_lineage output pipes into lineage_flow", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  w <- dplyr::tbl(con, "orders") |>
    dplyr::select(order_id, amount) |>
    extract_lineage() |>
    lineage_flow()

  expect_s3_class(w, "htmlwidget")
  expect_length(w$x$nodes, 2)
  expect_length(w$x$edges, 2)
})

skip_if_no_duckdb_stack <- function() {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("DBI")
  testthat::skip_if_not_installed("withr")
}

test_that("copy_inline() frames trace as sourceless values", {
  skip_if_no_duckdb_stack()
  con <- local_duckdb()

  inline <- dbplyr::copy_inline(
    con,
    data.frame(customer_id = 1, region = "a", stringsAsFactors = FALSE)
  )

  # Bare values table: the columns are inlined literals with no base
  # table, matching how the sqlglot engine treats VALUES
  lineage <- extract_lineage(inline)
  expect_identical(lineage$metadata$engine, "r")
  expect_identical(edge_set(lineage), character(0))
  expect_identical(node_columns(lineage, "output"), c("customer_id", "region"))

  # Joined onto a real table, the real columns still trace and the
  # values columns stay sourceless instead of crashing the walk
  joined <- dplyr::tbl(con, "orders") |>
    dplyr::select(order_id, customer_id) |>
    dplyr::left_join(inline, by = "customer_id")
  lineage <- extract_lineage(joined)
  expect_identical(lineage$metadata$engine, "r")
  expect_edges(lineage, c(
    "orders.order_id -> order_id",
    "orders.customer_id -> customer_id"
  ))

  # The values-side join key has no sources; indirect collection must
  # cope rather than error
  lineage <- extract_lineage(joined, include_indirect = TRUE)
  expect_identical(lineage$metadata$engine, "r")
})

test_that("database column comments become labels on the R path", {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("DBI")
  testthat::skip_if_not_installed("withr")
  con <- local_duckdb()
  DBI::dbExecute(con, "COMMENT ON COLUMN orders.amount IS 'Order amount'")

  lineage <- dplyr::tbl(con, "orders") |>
    dplyr::select(customer_id, amount) |>
    extract_lineage()

  expect_identical(lineage$metadata$engine, "r")
  orders <- Filter(function(n) n$id == "orders", lineage$nodes)[[1]]
  expect_identical(orders$data$columnLabels, list(amount = "Order amount"))

  event <- jsonlite::fromJSON(
    lineage_openlineage(lineage, run_id = "x", event_time = "t"),
    simplifyVector = FALSE
  )
  fields <- event$inputs[[1]]$facets$schema$fields
  by_name <- stats::setNames(
    fields,
    vapply(fields, `[[`, character(1), "name")
  )
  expect_identical(by_name$amount$description, "Order amount")
  expect_null(by_name$customer_id$description)
})

test_that("the sqlglot path harvests column comments too", {
  skip_if_no_db_stack()
  con <- local_duckdb()
  DBI::dbExecute(con, "COMMENT ON COLUMN orders.amount IS 'Order amount'")

  lineage <- dplyr::tbl(con, "orders") |>
    dplyr::group_by(customer_id) |>
    dplyr::summarise(total = sum(amount, na.rm = TRUE)) |>
    extract_lineage(engine = "sqlglot")

  orders <- Filter(function(n) n$id == "orders", lineage$nodes)[[1]]
  expect_identical(orders$data$columnLabels, list(amount = "Order amount"))
})

test_that("a labels argument wins over a database comment", {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("DBI")
  testthat::skip_if_not_installed("withr")
  con <- local_duckdb()
  DBI::dbExecute(con, "COMMENT ON COLUMN orders.amount IS 'From the comment'")

  lineage <- dplyr::tbl(con, "orders") |>
    dplyr::select(amount) |>
    extract_lineage(labels = list(orders = c(amount = "From the argument")))

  orders <- Filter(function(n) n$id == "orders", lineage$nodes)[[1]]
  expect_identical(orders$data$columnLabels$amount, "From the argument")
})

test_that("schema-qualified tables harvest their own comments", {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("DBI")
  testthat::skip_if_not_installed("withr")
  con <- local_duckdb()
  DBI::dbExecute(con, "CREATE SCHEMA stg")
  DBI::dbExecute(con, "CREATE TABLE stg.orders AS SELECT * FROM orders")
  DBI::dbExecute(con, "COMMENT ON COLUMN orders.amount IS 'Main comment'")
  DBI::dbExecute(con, "COMMENT ON COLUMN stg.orders.amount IS 'Staging comment'")

  lineage <- dplyr::tbl(con, DBI::Id("stg", "orders")) |>
    dplyr::select(order_id, amount) |>
    extract_lineage(engine = "r")

  stg <- Filter(function(n) n$id == "stg.orders", lineage$nodes)[[1]]
  expect_identical(stg$data$columnLabels, list(amount = "Staging comment"))
})

# --- simulated tables --------------------------------------------------

# No database behind them: the connection cannot list a table's columns,
# but dbplyr knows them
orders_sim <- function(con = NULL) {
  dbplyr::tbl_lazy(data.frame(id = 1, amount = 2), con = con, name = "orders")
}
customers_sim <- function(con = NULL) {
  dbplyr::tbl_lazy(data.frame(id = 1, name = "a"), con = con, name = "customers")
}

expect_engines_agree <- function(query, label, include_indirect = FALSE) {
  r_lineage <- extract_lineage(
    query,
    engine = "r", include_indirect = include_indirect
  )
  expect_no_warning(
    sqlglot_lineage <- extract_lineage(
      query,
      engine = "sqlglot", include_indirect = include_indirect
    )
  )
  expect_identical(
    edge_kind_set(sqlglot_lineage), edge_kind_set(r_lineage),
    label = label
  )
  expect_identical(
    node_ids(sqlglot_lineage), node_ids(r_lineage),
    label = label
  )
}

test_that("the sqlglot engine uses the columns a simulated table knows", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  expect_no_warning(
    filtered <- orders_sim() |>
      dplyr::filter(amount > 1) |>
      extract_lineage(engine = "sqlglot")
  )
  expect_edges(filtered, c(
    "orders.id -> id",
    "orders.amount -> amount"
  ))

  expect_no_warning(
    computed <- orders_sim() |>
      dplyr::filter(amount > 1) |>
      dplyr::mutate(double = amount * 2) |>
      extract_lineage(engine = "sqlglot")
  )
  expect_edges(computed, c(
    "orders.id -> id",
    "orders.amount -> amount",
    "orders.amount -> double"
  ))

  expect_no_warning(
    joined <- orders_sim() |>
      dplyr::left_join(customers_sim(), by = "id") |>
      extract_lineage(engine = "sqlglot")
  )
  expect_edges(joined, c(
    "orders.id -> id",
    "orders.amount -> amount",
    "customers.name -> name"
  ))
})

test_that("the engines agree on simulated tables", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  orders <- orders_sim()
  customers <- customers_sim()
  refunds <- dbplyr::tbl_lazy(data.frame(id = 1, amount = 2), name = "refunds")

  # One shape per kind of query node, since each keeps its tables in a
  # different place
  queries <- list(
    bare = orders,
    filtered = dplyr::filter(orders, amount > 1),
    filtered_mutate = orders |>
      dplyr::filter(amount > 1) |>
      dplyr::mutate(double = amount * 2),
    left_join = dplyr::left_join(orders, customers, by = "id"),
    three_way_join = orders |>
      dplyr::left_join(customers, by = "id") |>
      dplyr::left_join(refunds, by = "id"),
    join_of_filtered = dplyr::filter(orders, amount > 1) |>
      dplyr::left_join(dplyr::filter(customers, name != "z"), by = "id"),
    right_join = dplyr::right_join(orders, customers, by = "id"),
    full_join = dplyr::full_join(orders, customers, by = "id"),
    unioned = orders |>
      dplyr::union_all(refunds) |>
      dplyr::union_all(dplyr::filter(orders, amount > 1)),
    set_difference = dplyr::setdiff(orders, refunds)
  )

  for (nm in names(queries)) {
    expect_engines_agree(queries[[nm]], nm)
    expect_engines_agree(
      queries[[nm]], paste(nm, "(indirect)"),
      include_indirect = TRUE
    )
  }
  # Direct edges only: semi_join() renders as WHERE EXISTS, so sqlglot
  # calls its keys filters where the R engine calls them joins
  expect_engines_agree(
    dplyr::semi_join(orders, customers, by = "id"), "semi_join"
  )
})

test_that("simulated tables trace on backends that quote names differently", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  backends <- list(
    postgres = dbplyr::simulate_postgres(),
    mssql = dbplyr::simulate_mssql(),
    mysql = dbplyr::simulate_mysql(),
    sqlite = dbplyr::simulate_sqlite()
  )
  for (nm in names(backends)) {
    orders_sim(backends[[nm]]) |>
      dplyr::filter(amount > 1) |>
      dplyr::right_join(customers_sim(backends[[nm]]), by = "id") |>
      expect_engines_agree(nm)
  }
})

test_that("the engines agree on filters after a summary", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  # dbplyr writes these as HAVING
  backends <- list(
    postgres = dbplyr::simulate_postgres(),
    mssql = dbplyr::simulate_mssql(),
    snowflake = dbplyr::simulate_snowflake(),
    oracle = dbplyr::simulate_oracle()
  )
  for (nm in names(backends)) {
    orders_sim(backends[[nm]]) |>
      dplyr::group_by(id) |>
      dplyr::summarise(total = sum(amount, na.rm = TRUE)) |>
      dplyr::filter(total > 1) |>
      expect_engines_agree(nm, include_indirect = TRUE)
  }
})

test_that("arrange() by a selected column sorts the others", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  # dbplyr writes arrange() into the same SELECT as the verb before it
  backends <- list(
    duckdb = dbplyr::simulate_dbi("duckdb_connection"),
    postgres = dbplyr::simulate_postgres(),
    mssql = dbplyr::simulate_mssql(),
    oracle = dbplyr::simulate_oracle(),
    spark = dbplyr::simulate_spark_sql()
  )
  for (nm in names(backends)) {
    df <- dbplyr::tbl_lazy(mutate_df(), con = backends[[nm]], name = "df")
    df |>
      dplyr::select(id, a) |>
      dplyr::arrange(dplyr::desc(a), id) |>
      expect_engines_agree(nm, include_indirect = TRUE)

    computed <- df |>
      dplyr::transmute(id, m = a + b) |>
      dplyr::arrange(m)
    summarised <- df |>
      dplyr::group_by(g) |>
      dplyr::summarise(total = sum(a, na.rm = TRUE)) |>
      dplyr::arrange(dplyr::desc(total))
    for (engine in c("r", "sqlglot")) {
      lineage <- extract_lineage(
        computed,
        engine = engine, include_indirect = TRUE
      )
      expect_identical(edge_kind_set(lineage), c(
        "df.a -> id [sort]",
        "df.a -> m [transformation]",
        "df.b -> id [sort]",
        "df.b -> m [transformation]",
        "df.id -> id [identity]"
      ), label = paste(nm, engine))

      lineage <- extract_lineage(
        summarised,
        engine = engine, include_indirect = TRUE
      )
      expect_identical(edge_kind_set(lineage), c(
        "df.a -> g [sort]",
        "df.a -> total [aggregation]",
        "df.g -> g [identity]",
        "df.g -> total [group_by]"
      ), label = paste(nm, engine))
    }

    # `a` is both a column of df and the new name of b
    df |>
      dplyr::transmute(id, a = b) |>
      dplyr::arrange(a) |>
      expect_engines_agree(paste(nm, "(replaced)"), include_indirect = TRUE)
  }
})

test_that("the engines agree on which dialects sort by the new column", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  # Connections that quote names in a way the dialect reads. Athena is not
  # here because the versions of sqlglot do not agree on it.
  backtick <- dbplyr::simulate_spark_sql()
  double <- dbplyr::simulate_dbi()
  new_column <- list(
    bigquery = backtick, clickhouse = backtick, databricks = backtick,
    hive = backtick, spark = backtick, spark2 = backtick,
    presto = double, trino = double
  )
  table_column <- list(
    mysql = backtick, sqlite = backtick, duckdb = double, oracle = double,
    postgres = double, redshift = double, snowflake = double, tsql = double
  )

  expect_sorted_by <- function(source, cons) {
    for (dialect in names(cons)) {
      query <- dbplyr::tbl_lazy(
        mutate_df(),
        con = cons[[dialect]], name = "df"
      ) |>
        dplyr::transmute(id, a = b) |>
        dplyr::arrange(abs(a))
      for (engine in c("r", "sqlglot")) {
        lineage <- extract_lineage(
          query,
          engine = engine, dialect = dialect, include_indirect = TRUE
        )
        expect_identical(
          grep("-> id \\[sort\\]", edge_kind_set(lineage), value = TRUE),
          paste0("df.", source, " -> id [sort]"),
          label = paste(dialect, engine)
        )
      }
    }
  }
  expect_sorted_by("b", new_column)
  expect_sorted_by("a", table_column)
})

test_that("a filter on a window function traces like QUALIFY", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  dplyr_lineage <- dbplyr::tbl_lazy(mutate_df(), name = "df") |>
    dplyr::group_by(g) |>
    dplyr::filter(dplyr::row_number(b) == 1) |>
    extract_lineage(engine = "r", include_indirect = TRUE)
  sql_lineage <- extract_lineage(
    "SELECT * FROM df
     QUALIFY ROW_NUMBER() OVER (PARTITION BY g ORDER BY b) = 1",
    schema = list(df = mutate_cols), include_indirect = TRUE
  )
  expect_identical(edge_kind_set(sql_lineage), edge_kind_set(dplyr_lineage))
})

test_that("plain and schema-qualified simulated tables trace together", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  regions <- dbplyr::tbl_lazy(
    data.frame(id = 1, region = "a"),
    name = dbplyr::in_schema("stg", "regions")
  )
  expect_engines_agree(dplyr::filter(regions, id > 0), "qualified")
  expect_engines_agree(
    dplyr::left_join(orders_sim(), regions, by = "id"),
    "plain and qualified"
  )
})

test_that("a schema argument wins over a simulated table's own columns", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  lineage <- orders_sim() |>
    dplyr::filter(amount > 1) |>
    extract_lineage(
      engine = "sqlglot",
      schema = list(orders = c("id", "amount", "status"))
    )
  expect_edges(lineage, c(
    "orders.id -> id",
    "orders.amount -> amount",
    "orders.status -> status"
  ))
})

test_that("simulated tables whose columns are unknown still warn", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  # dbplyr knows what the raw query returns, not what is in raw_orders
  raw_sql <- dplyr::tbl(
    dbplyr::simulate_dbi(),
    dbplyr::sql("SELECT * FROM raw_orders"),
    vars = c("id", "amount")
  )
  expect_warning(
    extract_lineage(raw_sql, engine = "sqlglot"),
    "no schema is available to expand it"
  )

  # Unnamed frames are all called "df", so the SQL reads one table twice
  same_name <- dplyr::left_join(
    dbplyr::lazy_frame(id = 1, amount = 2),
    dbplyr::lazy_frame(id = 1, name = "a"),
    by = "id"
  )
  expect_warning(
    extract_lineage(same_name, engine = "sqlglot"),
    "no schema is available to expand it"
  )
})

test_that("harvest_schema() asks the connection before the query tree", {
  skip_if_no_db_stack()
  con <- local_duckdb()

  schema <- harvest_schema(
    con,
    "SELECT * FROM orders JOIN archive USING (order_id)",
    known = list(orders = "stale", archive = c("order_id", "note"))
  )
  expect_identical(schema$orders$amount, "numeric")
  expect_null(schema$orders$stale)
  expect_identical(schema$archive, c("order_id", "note"))
})

test_that("the sqlglot fallback keeps a simulated table's other columns", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  query <- orders_sim() |>
    dplyr::filter(amount > 1) |>
    dplyr::mutate(double = dbplyr::sql("amount * 2"))

  expect_no_warning(
    expect_message(
      lineage <- extract_lineage(query),
      "Falling back to the sqlglot engine"
    )
  )
  expect_identical(lineage$metadata$engine, "sqlglot")
  expect_edges(lineage, c(
    "orders.id -> id",
    "orders.amount -> amount",
    "orders.amount -> double"
  ))
})

# --- letter case ------------------------------------------------------

test_that("the engines agree whatever case names are in", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  # postgres folds bare names to lower case, snowflake and oracle to upper;
  # case always matters to mysql and never to the last two
  backends <- list(
    postgres = dbplyr::simulate_postgres(),
    snowflake = dbplyr::simulate_snowflake(),
    oracle = dbplyr::simulate_oracle(),
    mysql = dbplyr::simulate_mysql(),
    mssql = dbplyr::simulate_mssql(),
    sqlite = dbplyr::simulate_sqlite()
  )
  cases <- list(lower = tolower, upper = toupper, mixed = tools::toTitleCase)
  # Tables and columns vary separately, because clinical data often has
  # USUBJID in a table called dm
  grid <- expand.grid(
    columns = names(cases), tables = names(cases), backend = names(backends),
    stringsAsFactors = FALSE
  )

  for (i in seq_len(nrow(grid))) {
    column_case <- cases[[grid$columns[i]]]
    table_case <- cases[[grid$tables[i]]]
    sim <- function(table, columns) {
      dbplyr::tbl_lazy(
        stats::setNames(data.frame(1, 2), column_case(columns)),
        con = backends[[grid$backend[i]]], name = table_case(table)
      )
    }
    age <- as.name(column_case("age"))
    query <- sim("dm", c("usubjid", "age")) |>
      dplyr::filter(!!age > 65) |>
      dplyr::mutate(!!column_case("double") := !!age * 2) |>
      dplyr::left_join(
        sim("adlb", c("usubjid", "aval")),
        by = column_case("usubjid")
      )
    expect_engines_agree(
      query,
      sprintf(
        "%s, %s table, %s columns",
        grid$backend[i], grid$tables[i], grid$columns[i]
      ),
      include_indirect = TRUE
    )
  }
})

test_that("upper-case tables keep their names, types, and comments", {
  skip_if_no_db_stack()
  con <- local_duckdb()
  DBI::dbWriteTable(con, "ADLB", data.frame(USUBJID = "a", AVAL = 1))
  DBI::dbExecute(con, "COMMENT ON COLUMN ADLB.AVAL IS 'Analysis value'")

  lineage <- dplyr::tbl(con, "ADLB") |>
    dplyr::mutate(DOUBLE = AVAL * 2) |>
    dplyr::filter(DOUBLE > 1) |>
    extract_lineage(engine = "sqlglot")

  expect_edges(lineage, c(
    "ADLB.USUBJID -> USUBJID",
    "ADLB.AVAL -> AVAL",
    "ADLB.AVAL -> DOUBLE"
  ))
  edges <- lineage_edges(lineage)
  expect_match(edges$expression[edges$target_column == "DOUBLE"], "AVAL")
  adlb <- Filter(function(n) n$id == "ADLB", lineage$nodes)[[1]]
  expect_identical(adlb$data$columnTypes$AVAL, "numeric")
  expect_identical(adlb$data$columnLabels, list(AVAL = "Analysis value"))
})

test_that("names that differ only in case stay apart", {
  skip_if_no_db_stack()
  skip_if_no_r_engine()
  con <- local_duckdb()
  DBI::dbWriteTable(con, "ADLB", data.frame(USUBJID = "a", AVAL = 1))
  DBI::dbWriteTable(con, "adsl", data.frame(usubjid = "a", AGE = 65))
  adlb <- dplyr::tbl(con, "ADLB")

  adlb |>
    dplyr::left_join(dplyr::tbl(con, "adsl"), by = c(USUBJID = "usubjid")) |>
    expect_engines_agree("join", include_indirect = TRUE)
  adlb |>
    dplyr::mutate(DOUBLE = AVAL * 2) |>
    dplyr::rename_with(tolower) |>
    dplyr::filter(double > 1) |>
    expect_engines_agree("rename_with", include_indirect = TRUE)
})

test_that("a name keeps its spelling when another differs only in case", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  backends <- list(
    postgres = dbplyr::simulate_postgres(),
    snowflake = dbplyr::simulate_snowflake()
  )
  for (backend in names(backends)) {
    sim <- function(table, columns) {
      dbplyr::tbl_lazy(
        stats::setNames(data.frame(1, 2), columns),
        con = backends[[backend]], name = table
      )
    }
    upper <- sim("ADLB", c("USUBJID", "AVAL"))
    lower <- sim("vs", c("usubjid", "aval"))
    queries <- list(
      upper_first = dplyr::left_join(upper, lower, by = c(USUBJID = "usubjid")),
      lower_first = dplyr::left_join(lower, upper, by = c(usubjid = "USUBJID")),
      no_names_mentioned = dplyr::cross_join(upper, lower),
      lower_added = dplyr::mutate(upper, aval = 1),
      upper_added = dplyr::mutate(lower, AVAL = 1),
      one_table = sim("vs", c("AVAL", "aval")) |>
        dplyr::mutate(double = aval * 2) |>
        dplyr::filter(double > 1)
    )
    for (query in names(queries)) {
      expect_engines_agree(
        queries[[query]], paste(backend, query),
        include_indirect = TRUE
      )
    }
  }
})

test_that("raw SQL finds a column spelled in another case", {
  skip_if_no_db_stack()
  con <- local_duckdb()
  DBI::dbWriteTable(con, "ADLB", data.frame(USUBJID = "a", AVAL = 1))

  fragment <- dplyr::tbl(con, "ADLB") |>
    dplyr::transmute(DOUBLE = dbplyr::sql("aval * 2"))
  expect_edges(
    extract_lineage(fragment, engine = "sqlglot"),
    "ADLB.AVAL -> DOUBLE"
  )

  whole_query <- dplyr::tbl(con, dbplyr::sql("SELECT aval FROM ADLB")) |>
    dplyr::mutate(DOUBLE = AVAL * 2)
  expect_edges(
    extract_lineage(whole_query, engine = "sqlglot"),
    c("ADLB.AVAL -> AVAL", "ADLB.AVAL -> DOUBLE")
  )

  # A bare name means the upper-case column on snowflake, and only there
  bare <- dbplyr::tbl_lazy(
    data.frame(ID = 1, AMOUNT = 2),
    con = dbplyr::simulate_snowflake(), name = "ORDERS"
  ) |>
    dplyr::transmute(DOUBLE = dbplyr::sql("amount * 2"))
  expect_edges(
    extract_lineage(bare, engine = "sqlglot"),
    "ORDERS.AMOUNT -> DOUBLE"
  )
})

test_that("a schema argument may spell a table's bare names in any case", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  lineage <- dbplyr::tbl_lazy(
    data.frame(ID = 1, AMOUNT = 2),
    con = dbplyr::simulate_snowflake(), name = "ORDERS"
  ) |>
    dplyr::filter(AMOUNT > 1) |>
    extract_lineage(
      engine = "sqlglot",
      schema = list(orders = c("id", "amount", "status"))
    )
  expect_edges(lineage, c(
    "ORDERS.ID -> ID",
    "ORDERS.AMOUNT -> AMOUNT",
    "ORDERS.STATUS -> STATUS"
  ))
})

test_that("upper-case models connect when they need different engines", {
  skip_if_no_db_stack()
  skip_if_no_r_engine()
  con <- local_duckdb()
  DBI::dbWriteTable(con, "ADLB", data.frame(USUBJID = "a", AVAL = 1))
  DBI::dbWriteTable(con, "SILVER", data.frame(USUBJID = "a", DOUBLE = 2))

  # Only the first model has raw SQL, so only it goes to sqlglot
  expect_no_warning(
    suppressMessages(lineage <- extract_lineage(list(
      SILVER = dplyr::tbl(con, "ADLB") |>
        dplyr::transmute(USUBJID, DOUBLE = dbplyr::sql("AVAL * 2")),
      GOLD = dplyr::tbl(con, "SILVER") |>
        dplyr::transmute(HIGH = DOUBLE > 1)
    )))
  )
  expect_edges(lineage, c(
    "ADLB.USUBJID -> USUBJID",
    "ADLB.AVAL -> DOUBLE",
    "SILVER.DOUBLE -> HIGH"
  ))
  expect_identical(node_columns(lineage, "SILVER"), c("DOUBLE", "USUBJID"))
})

# --- mutate family ----------------------------------------------------

test_that("the sqlglot engine matches the mutate-family expectations", {
  skip_if_no_db_stack()

  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "df", mutate_df())

  run_mutate_shapes(
    engine = "sqlglot",
    input = function(df) dplyr::tbl(con, "df"),
    extract = function(x, ii) {
      extract_lineage(x, engine = "sqlglot", include_indirect = ii)
    }
  )
})

# --- shared windows ---------------------------------------------------

# Postgres, MySQL, SQLite, and Spark get `OVER win1` and a WINDOW clause
# from dbplyr when two expressions share a window. duckdb does not

test_that("the engines agree on windows that dbplyr names", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()
  testthat::skip_if_not_installed("RSQLite")
  testthat::skip_if_not_installed("withr")

  con <- DBI::dbConnect(RSQLite::SQLite(), ":memory:")
  withr::defer(DBI::dbDisconnect(con))
  DBI::dbWriteTable(con, "df", mutate_df())
  simulated <- function(con) {
    dbplyr::tbl_lazy(mutate_df(), con = con, name = "df")
  }
  tables <- list(
    sqlite = dplyr::tbl(con, "df"),
    postgres = simulated(dbplyr::simulate_postgres()),
    mysql = simulated(dbplyr::simulate_mysql()),
    spark = simulated(dbplyr::simulate_spark_sql())
  )
  for (nm in names(tables)) {
    shared <- tables[[nm]] |>
      dplyr::group_by(g) |>
      dplyr::mutate(
        sa = sum(a, na.rm = TRUE),
        sb = sum(b, na.rm = TRUE)
      )
    expect_match(
      as.character(dbplyr::sql_render(shared)), "WINDOW",
      fixed = TRUE, label = nm
    )
    # The outer query has a win1 of its own
    nested <- shared |>
      dplyr::group_by(c) |>
      dplyr::mutate(
        ma = max(sa, na.rm = TRUE),
        mb = max(sb, na.rm = TRUE)
      )
    for (ii in c(FALSE, TRUE)) {
      expect_engines_agree(shared, paste(nm, "shared"), include_indirect = ii)
      expect_engines_agree(nested, paste(nm, "nested"), include_indirect = ii)
    }
  }
})

test_that("the mutate family traces on a backend that names shared windows", {
  skip_if_no_sqlglot()
  skip_if_no_r_engine()

  run_mutate_shapes(
    engine = "sqlglot",
    input = function(df) {
      dbplyr::tbl_lazy(df, con = dbplyr::simulate_postgres(), name = "df")
    },
    extract = function(x, ii) {
      extract_lineage(x, engine = "sqlglot", include_indirect = ii)
    }
  )
})
