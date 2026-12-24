# The duckplyr engine renders the frame's duckdb relation to SQL,
# rewrites it (pointer scans to named tables, aggregate macros to
# standard spellings), and analyzes it with the sqlglot engine. These
# tests use real duckplyr objects; the shapes pin the rewrite rules and
# kind propagation through the wrapper SELECT * every later verb adds.

skip_if_no_duckplyr_engine <- function() {
  skip_if_no_sqlglot()
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("duckdb")
  testthat::skip_if_not_installed("duckplyr", "1.0.0")
  testthat::skip_if_not(
    duckplyr_engine_available(),
    "duckdb's relational API is not available"
  )
}

points_ddt <- function() {
  duckplyr::as_duckdb_tibble(data.frame(x = 1:3, g = c("a", "b", "a")))
}

weights_ddt <- function() {
  duckplyr::as_duckdb_tibble(data.frame(g = c("a", "b"), w = c(10, 20)))
}

test_that("a base duckplyr frame maps every column to itself", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::mutate(z = x + 1) |>
    extract_lineage()

  expect_edges(lineage, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> z"
  ))
  expect_identical(lineage$metadata$engine, "duckplyr")
  expect_identical(lineage$metadata$dialect, "duckdb")
  expect_identical(lineage$metadata$models$output$namespace, "duckdb")
})

test_that("the recorded SQL is rewritten and deterministic", {
  skip_if_no_duckplyr_engine()

  sql <- points_ddt() |>
    dplyr::mutate(z = x + 1) |>
    extract_lineage() |>
    (\(l) l$metadata$models$output$sql)()

  # pointer scans and session-specific aliases are normalized away
  expect_match(sql, "FROM df AS q1", fixed = TRUE)
  expect_no_match(sql, "r_dataframe_scan")
  expect_no_match(sql, "dataframe_[0-9]")
})

test_that("chained mutates resolve through the nested projections", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::mutate(a = x + 1) |>
    dplyr::mutate(b = a * 2) |>
    extract_lineage()

  expect_edges(lineage, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> a",
    "df.x -> b"
  ))
})

test_that("conditional mutates classify as transformations", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::mutate(t = dplyr::if_else(x > 1, "hi", "lo")) |>
    extract_lineage()

  t_edge <- Filter(
    function(e) identical(e$targetHandle, "t"),
    lineage$edges
  )[[1]]
  expect_identical(t_edge$data$transformation, "transformation")
})

test_that("mutate-then-filter keeps sources and kinds through the wrapper", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::mutate(z = x + 1) |>
    dplyr::filter(z > 2) |>
    extract_lineage()

  # The verb after a projection wraps it in SELECT *; the computed column
  # keeps its kind and expression through that identity hop
  expect_edges(lineage, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> z"
  ))
  z_edge <- Filter(
    function(e) identical(e$targetHandle, "z"),
    lineage$edges
  )[[1]]
  expect_identical(z_edge$data$transformation, "transformation")
  expect_match(z_edge$data$expression, "(x, 1.0)", fixed = TRUE)
})

test_that("filter-only pipelines recover columns via the retry schema", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::filter(x > 1) |>
    extract_lineage(include_indirect = TRUE)

  expect_edges(lineage, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> g"
  ))
})

test_that("summarise classifies aggregates and keys group columns", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::summarise(
      n = dplyr::n(),
      nd = dplyr::n_distinct(x),
      m = mean(x),
      s = sum(x),
      .by = g
    ) |>
    extract_lineage(include_indirect = TRUE)

  types <- vapply(
    Filter(
      function(e) {
        # direct aggregate edges only; the group key also fans out
        # indirect group_by edges to these targets
        e$targetHandle %in% c("nd", "m", "s") &&
          identical(e$sourceHandle, "x")
      },
      lineage$edges
    ),
    function(e) e$data$transformation,
    character(1)
  )
  expect_identical(unique(types), "aggregation")
  # n() reads no column; the grouping key arrives as identity plus its
  # group_by role is covered by the direct edge dedup
  group_edge <- Filter(
    function(e) identical(e$targetHandle, "g"),
    lineage$edges
  )[[1]]
  expect_identical(group_edge$data$transformation, "identity")
})

test_that("join keys coalesce both sides and suffixes are stripped", {
  skip_if_no_duckplyr_engine()

  lineage <- dplyr::left_join(points_ddt(), weights_ddt(), by = "g") |>
    extract_lineage(include_indirect = TRUE)

  expect_edges(lineage, c(
    "df_1.x -> x",
    "df_1.g -> g",
    "df_2.g -> g",
    "df_2.w -> w",
    "df_1.g -> x",
    "df_1.g -> w",
    "df_2.g -> x",
    "df_2.g -> w"
  ))
  key_edges <- Filter(
    function(e) identical(e$targetHandle, "g"),
    lineage$edges
  )
  for (edge in key_edges) {
    expect_identical(edge$data$transformation, "transformation")
  }
  # duckplyr's internal g_x/g_y join spellings never surface
  handles <- vapply(lineage$edges, function(e) e$sourceHandle, character(1))
  expect_false(any(grepl("_x$|_y$", handles)))
})

test_that("semi and anti joins keep x columns and mark keys indirect", {
  skip_if_no_duckplyr_engine()

  for (join in list(dplyr::semi_join, dplyr::anti_join)) {
    lineage <- join(points_ddt(), weights_ddt(), by = "g") |>
      extract_lineage(include_indirect = TRUE)

    expect_identical(node_columns(lineage, "output"), c("g", "x"))
    join_tables <- unique(vapply(
      Filter(
        function(e) {
          "join" %in% (e$data$transformations %||% e$data$transformation)
        },
        lineage$edges
      ),
      function(e) e$source,
      character(1)
    ))
    expect_true("df_2" %in% join_tables)
  }
})

test_that("arrange contributes sort columns through the retry schema", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::arrange(dplyr::desc(x)) |>
    extract_lineage(include_indirect = TRUE)

  sort_edges <- Filter(
    function(e) {
      "sort" %in% (e$data$transformations %||% e$data$transformation)
    },
    lineage$edges
  )
  expect_identical(unique(vapply(
    sort_edges,
    function(e) e$sourceHandle,
    character(1)
  )), "x")
})

test_that("distinct projects identity lineage", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::distinct(g) |>
    extract_lineage()

  expect_edges(lineage, "df.g -> g")
})

test_that("set operations keep both branches as sources", {
  skip_if_no_duckplyr_engine()

  lineage <- dplyr::union_all(
    dplyr::select(points_ddt(), g),
    dplyr::select(weights_ddt(), g)
  ) |>
    extract_lineage()

  expect_edges(lineage, c(
    "df_1.g -> g",
    "df_2.g -> g"
  ))
})

test_that("a frame unioned with itself still extracts", {
  skip_if_no_duckplyr_engine()

  d <- points_ddt()
  lineage <- dplyr::union_all(d, d) |> extract_lineage()

  # duckplyr may render one shared scan or one per branch; either way
  # every source is an in-memory scan feeding both columns
  expect_identical(node_columns(lineage, "output"), c("g", "x"))
  sources <- vapply(lineage$edges, function(e) e$source, character(1))
  expect_true(all(grepl("^df", sources)))
})

test_that("file-backed frames keep the path as the table and get types", {
  skip_if_no_duckplyr_engine()
  skip_if_not_installed("withr")

  dir <- withr::local_tempdir()
  path <- file.path(dir, "TestOrders.csv")
  write.csv(data.frame(oid = 1:2, amt = c(5, 6)), path, row.names = FALSE)

  lineage <- duckplyr::read_csv_duckdb(path) |>
    dplyr::mutate(big = amt * 2) |>
    extract_lineage()

  expect_edges(lineage, c(
    paste0(path, ".oid -> oid"),
    paste0(path, ".amt -> amt"),
    paste0(path, ".amt -> big")
  ))
  source_node <- Filter(function(n) n$id == path, lineage$nodes)[[1]]
  expect_identical(source_node$data$columnTypes$amt, "BIGINT")

  # a star top over the file binds through the DESCRIBE schema
  star <- duckplyr::read_csv_duckdb(path) |>
    dplyr::filter(amt > 5) |>
    extract_lineage()
  expect_edges(star, c(
    paste0(path, ".oid -> oid"),
    paste0(path, ".amt -> amt")
  ))
})

test_that("compute() frames read from the materialized temp table", {
  skip_if_no_duckplyr_engine()

  lineage <- points_ddt() |>
    dplyr::mutate(z = x + 1) |>
    dplyr::compute() |>
    dplyr::mutate(w = z * 2) |>
    extract_lineage()

  temp <- setdiff(node_ids(lineage), "output")
  expect_length(temp, 1)
  expect_match(temp, "^duckplyr_")
  expect_edges(lineage, c(
    paste0(temp, ".x -> x"),
    paste0(temp, ".g -> g"),
    paste0(temp, ".z -> z"),
    paste0(temp, ".z -> w")
  ))
  temp_node <- Filter(function(n) n$id == temp, lineage$nodes)[[1]]
  expect_identical(temp_node$data$columnTypes$z, "DOUBLE")
})

test_that("duckdb 2.0's SQL spelling is rewritten to the 1.x form", {
  rewritten <- rewrite_duckplyr_sql(paste(
    "SELECT \"+\"(x, CAST(1.0 AS DOUBLE)) AS y, lag(x, CAST(1 AS BIGINT)) AS p,",
    "CAST(x AS DOUBLE) AS z FROM \"temp\".main.duckplyr_ab12"
  ))
  expect_identical(
    rewritten$sql,
    paste(
      "SELECT \"+\"(x, 1.0) AS y, lag(x, 1) AS p,",
      "CAST(x AS DOUBLE) AS z FROM duckplyr_ab12"
    )
  )
})

test_that("both prudence modes extract", {
  skip_if_no_duckplyr_engine()

  for (prudence in c("lavish", "stingy")) {
    lineage <- duckplyr::duckdb_tibble(x = 1:3, .prudence = prudence) |>
      dplyr::mutate(y = x + 1) |>
      extract_lineage()
    expect_edges(lineage, c("df.x -> x", "df.x -> y"))
  }
})

test_that("a materialized frame still extracts", {
  skip_if_no_duckplyr_engine()

  q <- points_ddt() |> dplyr::mutate(z = x + 1)
  invisible(nrow(q)) # forces materialization

  expect_edges(extract_lineage(q), c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> z"
  ))
})

test_that("dbplyr-backed frames agree with the dbplyr engine", {
  skip_if_no_duckplyr_engine()
  skip_if_not_installed("dbplyr", "2.5.0")
  skip_if_not_installed("withr")

  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(
    con, "orders",
    data.frame(order_id = 1:2, customer_id = 1:2, amount = c(5, 6))
  )

  shape <- function(x) {
    x |>
      dplyr::mutate(v = amount * 2) |>
      dplyr::select(order_id, v)
  }
  duckplyr_lineage <- extract_lineage(
    shape(duckplyr::as_duckdb_tibble(dplyr::tbl(con, "orders")))
  )
  dbplyr_lineage <- extract_lineage(
    shape(dplyr::tbl(con, "orders")),
    engine = "r"
  )

  expect_identical(edge_set(duckplyr_lineage), edge_set(dbplyr_lineage))
  expect_identical(node_ids(duckplyr_lineage), node_ids(dbplyr_lineage))
  expect_identical(duckplyr_lineage$metadata$engine, "duckplyr")
})

test_that("engine choices route and refuse correctly", {
  skip_if_no_duckplyr_engine()

  q <- points_ddt() |> dplyr::mutate(z = x + 1)

  forced <- extract_lineage(q, engine = "sqlglot")
  expect_identical(forced$metadata$engine, "duckplyr")

  expect_error(
    extract_lineage(q, engine = "r"),
    "not inspectable from R"
  )
})

test_that("window functions classify as aggregates without helper columns", {
  skip_if_no_duckplyr_engine()

  # duckplyr renders mean() OVER (PARTITION BY g) and orders the result
  # by a ___row_number helper column; the helper never reaches the graph
  lineage <- points_ddt() |>
    dplyr::mutate(m = mean(x, na.rm = TRUE), .by = g) |>
    extract_lineage(include_indirect = TRUE)

  expect_edges(lineage, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> m",
    "df.g -> m"
  ))
  m_edge <- Filter(
    function(e) identical(e$targetHandle, "m"),
    lineage$edges
  )[[1]]
  expect_identical(m_edge$data$transformation, "aggregation")
  expect_identical(node_columns(lineage, "df"), c("g", "x"))
})

test_that("filters before and after a mutate resolve to real columns", {
  skip_if_no_duckplyr_engine()

  # A filter below the projection leaves a star over the nameless scan;
  # the retry schema covers the columns the projection reads
  before <- points_ddt() |>
    dplyr::filter(x > 1) |>
    dplyr::mutate(z = x + 1) |>
    extract_lineage(include_indirect = TRUE)
  expect_edges(before, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> z",
    "df.x -> g"
  ))

  # A filter on the computed column resolves through the derived table
  # to the column it was computed from, not to a phantom df.z
  after <- points_ddt() |>
    dplyr::mutate(z = x + 1) |>
    dplyr::filter(z > 2) |>
    extract_lineage(include_indirect = TRUE)
  expect_edges(after, c(
    "df.x -> x",
    "df.g -> g",
    "df.x -> z",
    "df.x -> g"
  ))
  expect_identical(node_columns(after, "df"), c("g", "x"))
})

test_that("verbs that keep every column can follow one another", {
  skip_if_no_duckplyr_engine()

  # Each of these wraps the one before in another SELECT *
  lineage <- points_ddt() |>
    dplyr::filter(x > 1) |>
    dplyr::arrange(g) |>
    dplyr::mutate(z = x + 1) |>
    extract_lineage(include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "df.g -> g [identity]",
    "df.g -> x [sort]",
    "df.g -> z [sort]",
    "df.x -> g [filter]",
    "df.x -> x [identity]",
    "df.x -> z [transformation]"
  ))
})

test_that("renames applied to the frame's names map onto the relation", {
  skip_if_no_duckplyr_engine()

  # rename_with() sets names on the ALTREP frame; the relation still
  # projects the old ones, and the star SQL binds through rel_names()
  suffixed <- points_ddt() |>
    dplyr::rename_with(~ paste0(.x, "_r")) |>
    extract_lineage()
  expect_edges(suffixed, c("df.x -> x_r", "df.g -> g_r"))
  expect_identical(node_columns(suffixed, "output"), c("g_r", "x_r"))

  # An explicit projection underneath; the computed column keeps its
  # kind through the rename
  upper <- points_ddt() |>
    dplyr::mutate(z = x + 1) |>
    dplyr::rename_with(toupper, c(x, z)) |>
    extract_lineage()
  expect_edges(upper, c("df.x -> X", "df.g -> g", "df.x -> Z"))
  z_edge <- Filter(
    function(e) identical(e$targetHandle, "Z"),
    upper$edges
  )[[1]]
  expect_identical(z_edge$data$transformation, "transformation")

  direct <- points_ddt()
  names(direct)[1] <- "ID"
  expect_edges(extract_lineage(direct), c("df.x -> ID", "df.g -> g"))
})

test_that("untranslatable functions explain the eager fallback", {
  skip_if_no_duckplyr_engine()

  # case_when() has no duckdb translation: duckplyr keeps the class but
  # the relation behind the frame is gone
  fallen <- points_ddt() |>
    dplyr::mutate(k = dplyr::case_when(x > 1 ~ "hi", TRUE ~ "lo"))
  expect_s3_class(fallen, "duckplyr_df")
  expect_error(extract_lineage(fallen), "fell back to eager dplyr")
  expect_error(extract_lineage(fallen), "DUCKPLYR_FALLBACK_INFO")
})

test_that("fallen-back pipelines get the data frame error with context", {
  skip_if_no_duckplyr_engine()

  # grouped mutate falls back to eager dplyr: the result is a plain
  # tibble and the lazy tree is gone
  fallen <- points_ddt() |>
    dplyr::group_by(g) |>
    dplyr::mutate(s = sum(x))
  expect_s3_class(fallen, "grouped_df")
  expect_error(extract_lineage(fallen), "fell back to eager dplyr")
})

# --- mutate family ----------------------------------------------------

test_that("mutate-family shapes match the shared expectations", {
  skip_if_no_duckplyr_engine()

  run_mutate_shapes(
    engine = "duckplyr",
    input = function(df) duckplyr::as_duckdb_tibble(df),
    extract = function(x, ii) extract_lineage(x, include_indirect = ii)
  )
})
