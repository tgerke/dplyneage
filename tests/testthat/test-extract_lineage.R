# Integration tests for the sqlglot-backed extraction. Each case here was
# chosen because a naive AST heuristic gets it wrong; sqlglot.lineage must
# produce these exact edge sets.

test_that("extract_lineage rejects non-SQL input", {
  skip_if_no_sqlglot()
  expect_error(extract_lineage(42), "character string, a lazy table")
  expect_error(extract_lineage(list()), "named list")
})

test_that("plain data frames get an error pointing to memdb_frame", {
  expect_error(
    extract_lineage(data.frame(x = 1)),
    "memdb_frame"
  )
})

test_that("simple single-table select", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("SELECT customer_id, name FROM customers")

  expect_edges(lineage, c(
    "customers.customer_id -> customer_id",
    "customers.name -> name"
  ))
  expect_identical(
    lineage$metadata$models$output$sql,
    "SELECT customer_id, name FROM customers"
  )
  expect_identical(lineage$metadata$dialect, "duckdb")
})

test_that("typed schemas bind columns and carry their types", {
  skip_if_no_sqlglot()

  # A named vector maps columns to types. reticulate turns named
  # atomic vectors into bare Python lists (names dropped), so without
  # normalize_schema_arg() this schema would arrive as a table whose
  # only columns are the type strings, and every source would be empty
  lineage <- extract_lineage(
    "SELECT c.name, order_date FROM customers AS c JOIN orders AS o ON c.id = o.customer_id",
    schema = list(
      customers = c(id = "INTEGER", name = "VARCHAR"),
      orders = c(customer_id = "INTEGER", order_date = "DATE")
    )
  )

  expect_edges(lineage, c(
    "customers.name -> name",
    "orders.order_date -> order_date"
  ))
  orders_node <- Filter(function(n) n$id == "orders", lineage$nodes)[[1]]
  expect_identical(orders_node$data$columnTypes$order_date, "DATE")
})

test_that("unqualified columns in a join resolve via schema", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT c.name, order_date FROM customers AS c JOIN orders AS o ON c.id = o.customer_id",
    schema = list(
      customers = c("id", "name"),
      orders = c("customer_id", "order_date")
    )
  )

  # order_date is unqualified in the SQL but belongs to orders
  expect_edges(lineage, c(
    "customers.name -> name",
    "orders.order_date -> order_date"
  ))
})

test_that("CTEs are traced through to base tables", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    WITH recent AS (
      SELECT customer_id, amount FROM orders WHERE order_date > 2024
    )
    SELECT customer_id, SUM(amount) AS total FROM recent GROUP BY customer_id
  ")

  expect_edges(lineage, c(
    "orders.customer_id -> customer_id",
    "orders.amount -> total"
  ))
  # the CTE itself must not appear as a table node
  expect_false("recent" %in% node_ids(lineage))
})

test_that("computed columns keep all their source tables", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT o.amount * t.rate AS usd
     FROM orders o JOIN fx t ON o.cur = t.cur"
  )

  expect_edges(lineage, c(
    "orders.amount -> usd",
    "fx.rate -> usd"
  ))
})

test_that("COALESCE across a full join keeps both sources", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT COALESCE(a.email, b.email) AS email
     FROM users a FULL JOIN archive b ON a.id = b.id"
  )

  expect_edges(lineage, c(
    "users.email -> email",
    "archive.email -> email"
  ))
})

test_that("UNION keeps both branches", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("SELECT id FROM t1 UNION ALL SELECT id FROM t2")

  expect_edges(lineage, c(
    "t1.id -> id",
    "t2.id -> id"
  ))
})

test_that("SELECT * expands when a schema is supplied", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT * FROM customers",
    schema = list(customers = c("id", "name"))
  )

  expect_edges(lineage, c(
    "customers.id -> id",
    "customers.name -> name"
  ))
})

test_that("SELECT * without a schema warns instead of failing silently", {
  skip_if_no_sqlglot()

  expect_warning(
    lineage <- extract_lineage("SELECT * FROM customers"),
    "schema"
  )
  expect_length(lineage$edges, 0)
})

test_that("schema-qualified tables stay distinct nodes", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT o.amount, r.status
     FROM stg.orders o JOIN raw.orders r ON o.order_id = r.order_id"
  )

  expect_edges(lineage, c(
    "stg.orders.amount -> amount",
    "raw.orders.status -> status"
  ))
  expect_identical(node_ids(lineage), c("output", "raw.orders", "stg.orders"))
})

test_that("qualified schema keys expand stars and attribute columns", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT * FROM stg.orders",
    schema = list("stg.orders" = c("order_id", "amount"))
  )

  expect_edges(lineage, c(
    "stg.orders.order_id -> order_id",
    "stg.orders.amount -> amount"
  ))
})

test_that("mixed-depth schemas are dropped with a warning", {
  skip_if_no_sqlglot()

  expect_warning(
    extract_lineage(
      "SELECT amount FROM stg.orders",
      schema = list("stg.orders" = "amount", customers = "id")
    ),
    "uniform nesting depth"
  )
})

test_that("literal columns appear in output without lineage edges", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("SELECT 1 AS flag, name FROM customers")

  expect_edges(lineage, "customers.name -> name")
  expect_true("flag" %in% node_columns(lineage, "output"))
})

test_that("sqlglot edges are classified and carry expressions", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage(
    "SELECT customer_id, SUM(amount) AS total
     FROM orders GROUP BY customer_id"
  )

  edges <- lineage_edges(lineage)
  agg <- edges[edges$target_column == "total", ]
  expect_identical(agg$transformation, "aggregation")
  expect_identical(agg$expression, "SUM(amount)")
  expect_identical(
    edges[edges$target_column == "customer_id", ]$transformation,
    "identity"
  )
})

test_that("kinds and expressions survive passthrough projections", {
  skip_if_no_sqlglot()

  # A CTE read back by name: the aggregate keeps its kind
  cte <- extract_lineage("
    WITH r AS (
      SELECT customer_id, SUM(amount) AS total FROM orders GROUP BY customer_id
    )
    SELECT customer_id, total FROM r WHERE total > 100
  ")
  edges <- lineage_edges(cte)
  total <- edges[edges$target_column == "total", ]
  expect_identical(total$transformation, "aggregation")
  expect_identical(total$expression, "SUM(amount)")
  expect_identical(
    edges[edges$target_column == "customer_id", ]$transformation,
    "identity"
  )

  # dbplyr's nested-select shape for chained mutates, star-expanded
  nested <- extract_lineage(
    "SELECT * FROM (SELECT *, a + b AS total FROM df) AS q",
    schema = list(df = c("a", "b"))
  )
  edges <- lineage_edges(nested)
  total <- edges[edges$target_column == "total", ]
  expect_setequal(total$source_column, c("a", "b"))
  expect_identical(unique(total$transformation), "transformation")
  expect_identical(unique(total$expression), "a + b")
  expect_identical(
    edges[edges$target_column == "a", ]$transformation,
    "identity"
  )

  # Set operations take the strongest branch kind
  unioned <- extract_lineage(
    "SELECT a AS x FROM df UNION ALL SELECT SUM(b) AS x FROM df",
    schema = list(df = c("a", "b"))
  )
  expect_identical(
    unique(lineage_edges(unioned)$transformation),
    "aggregation"
  )
})

test_that("indirect columns resolve through derived tables and CTEs", {
  skip_if_no_sqlglot()

  # dbplyr's shape for mutate() then filter(): the WHERE names a column
  # of the derived table, which resolves to the columns it was computed
  # from rather than to a phantom base column
  nested <- extract_lineage(
    "SELECT * FROM (SELECT *, a + b AS t FROM df) AS q01 WHERE t > 30",
    schema = list(df = c("a", "b", "g")),
    include_indirect = TRUE
  )
  edges <- lineage_edges(nested)
  expect_setequal(
    unique(edges[edges$transformation == "filter", "source_column"]),
    c("a", "b")
  )
  expect_identical(node_columns(nested, "df"), c("a", "b", "g"))

  # GROUP BY on a derived table's column
  grouped <- extract_lineage(
    "SELECT g, SUM(t) AS s
     FROM (SELECT g, a + b AS t FROM df) AS q01 GROUP BY g",
    schema = list(df = c("a", "b", "g")),
    include_indirect = TRUE
  )
  edges <- lineage_edges(grouped)
  expect_identical(
    edges[edges$transformation == "group_by", "source_column"],
    "g"
  )

  # A filter on a CTE's aggregate lands on the aggregated column
  cte <- extract_lineage("
    WITH r AS (
      SELECT customer_id, SUM(amount) AS total FROM orders GROUP BY customer_id
    )
    SELECT customer_id FROM r WHERE total > 100
  ", include_indirect = TRUE)
  edges <- lineage_edges(cte)
  expect_identical(
    unique(edges[edges$transformation == "filter", "source_column"]),
    "amount"
  )

  # A window's ORDER BY is a sort dependency of the other columns; the
  # OVER clause's columns are direct sources of the windowed one
  windowed <- extract_lineage(
    "SELECT a, SUM(b) OVER (PARTITION BY g ORDER BY d) AS run FROM df",
    schema = list(df = c("a", "b", "g", "d")),
    include_indirect = TRUE
  )
  edges <- lineage_edges(windowed)
  expect_identical(
    unique(edges[edges$transformation == "sort", "source_column"]),
    "d"
  )
  run <- edges[edges$target_column == "run", ]
  expect_setequal(run$source_column, c("b", "g", "d"))
  expect_identical(unique(run$transformation), "aggregation")
})

test_that("dialect is forwarded to sqlglot", {
  skip_if_no_sqlglot()

  # Postgres-style cast syntax parses under the postgres dialect
  lineage <- extract_lineage(
    "SELECT amount::text AS amount_chr FROM orders",
    dialect = "postgres"
  )

  expect_edges(lineage, "orders.amount -> amount_chr")
})

test_that("quoted names keep their case where bare names are folded", {
  skip_if_no_sqlglot()

  expect_edges(
    extract_lineage(
      'SELECT "AVAL" AS "BASE", Usubjid AS Id FROM adsl',
      dialect = "postgres"
    ),
    c("adsl.AVAL -> BASE", "adsl.usubjid -> id")
  )
  # These two store bare names in upper case, so "amount" is not amount
  for (dialect in c("snowflake", "oracle")) {
    expect_edges(
      extract_lineage(
        'SELECT "amount" AS "double", amount AS total FROM orders',
        dialect = dialect
      ),
      c("ORDERS.amount -> double", "ORDERS.AMOUNT -> TOTAL")
    )
  }
})

test_that("a schema covers quoted and bare names", {
  skip_if_no_sqlglot()

  expect_no_warning(
    starred <- extract_lineage(
      'SELECT * FROM "ADSL" WHERE "AGE" > 65',
      dialect = "postgres",
      schema = list(ADSL = c("USUBJID", "AGE"))
    )
  )
  expect_edges(starred, c("ADSL.USUBJID -> USUBJID", "ADSL.AGE -> AGE"))

  expect_no_warning(
    joined <- extract_lineage(
      'SELECT o.*, "name" FROM "orders" o JOIN "customers" c ON o."id" = c."id"',
      dialect = "snowflake",
      schema = list(orders = c("id", "amount"), customers = c("id", "name"))
    )
  )
  expect_edges(joined, c(
    "orders.id -> id",
    "orders.amount -> amount",
    "customers.name -> name"
  ))

  # The query decides which of the schema's names were meant as bare
  mixed <- extract_lineage(
    'SELECT o.id, "amount" FROM orders o JOIN customers c ON o.id = c.id',
    dialect = "snowflake",
    schema = list(orders = c("id", "amount"), customers = c("id", "name"))
  )
  expect_edges(mixed, c("ORDERS.ID -> ID", "ORDERS.amount -> amount"))
})

test_that("a query's own aliases do not decide how a table spells a column", {
  skip_if_no_sqlglot()

  # The tables have ID, AMOUNT, and NAME; the quoted names only come out
  snowflake <- function(sql) {
    extract_lineage(
      sql,
      dialect = "snowflake",
      schema = list(orders = c("id", "amount"), customers = c("id", "name"))
    )
  }
  expect_no_warning({
    through_star <- snowflake(
      'WITH o AS (SELECT * FROM orders),
       renamed AS (SELECT id AS "id", amount AS "amount" FROM o)
       SELECT * FROM renamed'
    )
    beside_star <- snowflake(
      'SELECT *, amount * 2 AS "amount" FROM orders ORDER BY "amount"'
    )
    joined <- snowflake(
      'SELECT o.id AS "id", name AS "name"
       FROM orders o JOIN customers c ON o.id = c.id ORDER BY "name"'
    )
    reused <- snowflake(
      'SELECT amount AS "amount", "amount" * 2 AS "double" FROM orders'
    )
    same_name <- snowflake(
      'WITH "orders" AS (SELECT * FROM orders) SELECT * FROM "orders"'
    )
  })
  expect_edges(through_star, c("ORDERS.ID -> id", "ORDERS.AMOUNT -> amount"))
  expect_edges(beside_star, c(
    "ORDERS.ID -> ID",
    "ORDERS.AMOUNT -> AMOUNT",
    "ORDERS.AMOUNT -> amount"
  ))
  expect_edges(joined, c("ORDERS.ID -> id", "CUSTOMERS.NAME -> name"))
  expect_edges(reused, c("ORDERS.AMOUNT -> amount", "ORDERS.AMOUNT -> double"))
  expect_edges(same_name, c("ORDERS.ID -> ID", "ORDERS.AMOUNT -> AMOUNT"))

  # The other way round, AVAL needs its quotes, and then so does USUBJID
  expect_edges(
    extract_lineage(
      'SELECT *, "AVAL" AS aval FROM adlb ORDER BY aval',
      dialect = "postgres",
      schema = list(adlb = c("USUBJID", "AVAL"))
    ),
    c("adlb.USUBJID -> USUBJID", "adlb.AVAL -> AVAL", "adlb.AVAL -> aval")
  )
})

test_that("bare names are reported in the case their dialect folds them to", {
  skip_if_no_sqlglot()

  folded <- function(dialect) {
    extract_lineage(
      "SELECT *, Amount * 2 AS Double FROM Orders WHERE Id > 1",
      dialect = dialect,
      schema = list(Orders = c("Id", "Amount"))
    )
  }
  for (dialect in c("duckdb", "postgres", "tsql")) {
    expect_edges(folded(dialect), c(
      "orders.id -> id",
      "orders.amount -> amount",
      "orders.amount -> double"
    ))
  }
  for (dialect in c("snowflake", "oracle")) {
    expect_edges(folded(dialect), c(
      "ORDERS.ID -> ID",
      "ORDERS.AMOUNT -> AMOUNT",
      "ORDERS.AMOUNT -> DOUBLE"
    ))
  }
})

test_that("expressions read as the query is written", {
  skip_if_no_sqlglot()

  expressions <- function(sql, dialect) {
    edges <- lineage_edges(extract_lineage(sql, dialect = dialect))
    stats::setNames(edges$expression, edges$target_column)
  }
  bare <- "WITH t AS (SELECT Aval * 2 AS Dbl FROM adlb)
           SELECT Dbl, Dbl + 1 AS Next FROM t"
  expect_identical(
    expressions(bare, "duckdb"),
    c(dbl = "Aval * 2", "next" = "Dbl + 1")
  )
  expect_identical(
    expressions(bare, "snowflake"),
    c(DBL = "Aval * 2", NEXT = "Dbl + 1")
  )
  quoted <- 'WITH t AS (SELECT "aval" * 2 AS "dbl" FROM adlb)
             SELECT "dbl", "dbl" + 1 AS "next" FROM t'
  expect_identical(
    expressions(quoted, "snowflake"),
    c(dbl = '"aval" * 2', "next" = '"dbl" + 1')
  )
})

test_that("include_indirect traces WHERE, JOIN ON, and GROUP BY columns", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT o.customer_id, SUM(o.amount) AS total
    FROM orders o JOIN customers c ON o.customer_id = c.id
    WHERE c.region = 'east'
    GROUP BY o.customer_id
  ", include_indirect = TRUE)

  edges <- lineage_edges(lineage)
  expect_identical(
    unique(edges[edges$transformation == "filter", "source_column"]),
    "region"
  )
  expect_in("id", edges[edges$transformation == "join", "source_column"])
  expect_in(
    "customer_id",
    edges[edges$transformation == "group_by", "source_column"]
  )
  expect_in("region", node_columns(lineage, "customers"))
})

test_that("indirect filters inside CTE bodies attribute to base tables", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    WITH recent AS (
      SELECT customer_id, amount FROM orders WHERE order_date > 100
    )
    SELECT customer_id, SUM(amount) AS total FROM recent GROUP BY customer_id
  ", include_indirect = TRUE)

  edges <- lineage_edges(lineage)
  filters <- edges[edges$transformation == "filter", ]
  expect_identical(unique(filters$source_table), "orders")
  expect_identical(unique(filters$source_column), "order_date")
})

test_that("a column filtered and window-sorted keeps one edge with both kinds", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT a, ROW_NUMBER() OVER (ORDER BY b) AS rn
    FROM t1 WHERE b > 0
  ", schema = list(t1 = c("a", "b")), include_indirect = TRUE)

  edge <- Filter(
    function(e) e$sourceHandle == "b" && e$targetHandle == "a",
    lineage$edges
  )
  expect_length(edge, 1L)
  expect_setequal(edge[[1]]$data$transformations, c("filter", "sort"))
  expect_identical(
    edge[[1]]$data$transformation,
    edge[[1]]$data$transformations[[1]]
  )
})

# Bare column names without a schema -----------------------------------
#
# sqlglot stopped attributing these in 30.22, and since 30.25 it rejects
# the whole query when one is spelled like an output alias. The Python
# module resolves them first; see _bind_names()

test_that("an alias spelled like its own source column still traces", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT id, COALESCE(amount, 0) AS amount FROM orders WHERE amount > 0
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "orders.amount -> amount [transformation]",
    "orders.amount -> id [filter]",
    "orders.id -> id [identity]"
  ))
})

test_that("a bare name can mean an earlier alias", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT a + 1 AS b, b * 2 AS c FROM t WHERE c > 10
  ", include_indirect = TRUE)

  expect_edges(lineage, c("t.a -> b", "t.a -> c"))
  expect_identical(node_columns(lineage, "t"), "a")
})

test_that("a column the query has already read beats an alias", {
  skip_if_no_sqlglot()

  expect_edges(
    extract_lineage("SELECT a + b AS a, a * 2 AS c FROM t"),
    c("t.a -> a", "t.b -> a", "t.a -> c")
  )
  # n is a column here: COUNT(*) could not be summed again
  expect_edges(
    extract_lineage("SELECT g, COUNT(*) AS n, SUM(n) AS total FROM t GROUP BY g"),
    c("t.g -> g", "t.n -> total")
  )
})

test_that("a window function can aggregate the alias of an aggregate", {
  skip_if_no_sqlglot()

  expect_edges(
    extract_lineage("
      SELECT g, SUM(a) AS s, SUM(s) OVER (ORDER BY g) AS total
      FROM df GROUP BY g
    "),
    c("df.g -> g", "df.a -> s", "df.a -> total", "df.g -> total")
  )
  # Nothing else can, so here s has to be a column
  expect_edges(
    extract_lineage("
      SELECT g, SUM(a) AS s, RANK() OVER (ORDER BY SUM(s)) AS place
      FROM df GROUP BY g
    "),
    c("df.g -> g", "df.a -> s", "df.s -> place")
  )
  expect_edges(
    extract_lineage("
      SELECT g, SUM(a) OVER () AS s, SUM(s) OVER () AS total FROM df
    "),
    c("df.g -> g", "df.a -> s", "df.s -> total")
  )
})

test_that("grouping by a constant's alias keeps the query's lineage", {
  skip_if_no_sqlglot()

  # Not GROUP BY 2020, which would mean the 2020th column
  expect_edges(
    extract_lineage("
      SELECT g, 2020 AS year, SUM(x) AS total FROM t GROUP BY g, year
    "),
    c("t.g -> g", "t.x -> total")
  )
})

test_that("table functions keep their own columns apart from a table's", {
  skip_if_no_sqlglot()

  expect_edges(
    extract_lineage(
      "SELECT id, tag FROM posts, UNNEST(tags) AS tag",
      dialect = "postgres"
    ),
    c("posts.id -> id", "posts.tags -> tag")
  )
  lineage <- extract_lineage("
    SELECT id, n FROM t CROSS JOIN generate_series(1, 9) AS g(n) WHERE x > n
  ", include_indirect = TRUE)
  expect_identical(node_columns(lineage, "t"), c("id", "x"))
})

test_that("a name two unknown tables could own leaves the rest traced", {
  skip_if_no_sqlglot()

  sql <- "
    SELECT c.id AS id, UPPER(name) AS name, o.total AS total
    FROM customers AS c JOIN orders AS o ON c.id = o.customer_id
    WHERE name <> ''
  "
  expect_warning(lineage <- extract_lineage(sql), NA)
  expect_edges(lineage, c("customers.id -> id", "orders.total -> total"))

  # One known table is enough to settle it
  expect_edges(
    extract_lineage(sql, schema = list(orders = c("customer_id", "total"))),
    c("customers.id -> id", "customers.name -> name", "orders.total -> total")
  )
})

test_that("a GROUP BY name follows the qualified column it was read from", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT c.name AS name, SUM(o.amount) AS total
    FROM customers AS c JOIN orders AS o ON c.id = o.customer_id
    GROUP BY name
  ", include_indirect = TRUE)

  edges <- lineage_edges(lineage)
  grouped <- edges[edges$transformation == "group_by", ]
  expect_identical(unique(grouped$source_table), "customers")
  expect_identical(unique(grouped$source_column), "name")
})

test_that("bare names resolve inside correlated subqueries and laterals", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT id FROM orders AS o
    WHERE EXISTS (SELECT 1 FROM returns WHERE order_id = o.id AND open)
  ", include_indirect = TRUE)
  expect_identical(node_columns(lineage, "returns"), c("open", "order_id"))
  expect_identical(node_columns(lineage, "orders"), "id")

  expect_edges(
    extract_lineage("
      SELECT id, doubled FROM orders, LATERAL (SELECT amount * 2 AS doubled)
    "),
    c("orders.id -> id", "orders.amount -> doubled")
  )
})

test_that("set operations resolve filters in every branch", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT k FROM (
      SELECT id AS k, z FROM a UNION ALL SELECT id AS k, z FROM b
    ) AS u WHERE z > 2
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "a.id -> k [identity]",
    "a.z -> k [filter]",
    "b.id -> k [identity]",
    "b.z -> k [filter]"
  ))
})

test_that("join keys are found inside a parenthesized FROM", {
  skip_if_no_sqlglot()

  # The form duckdb 2.0 renders every join in
  lineage <- extract_lineage("
    SELECT l.x FROM (t1 AS l JOIN t2 AS r ON (l.k = r.k))
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "t1.k -> x [join]",
    "t1.x -> x [identity]",
    "t2.k -> x [join]"
  ))
})

test_that("columns keep their own names through SELECT * without a schema", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    WITH src AS (SELECT * FROM raw.orders),
    kept AS (SELECT * FROM src WHERE qty > 1)
    SELECT id, amount * 2 AS doubled FROM kept ORDER BY ts
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "raw.orders.amount -> doubled [transformation]",
    "raw.orders.id -> id [identity]",
    "raw.orders.qty -> doubled [filter]",
    "raw.orders.qty -> id [filter]",
    "raw.orders.ts -> doubled [sort]",
    "raw.orders.ts -> id [sort]"
  ))
})

test_that("a star over a join takes each column from the table that can own it", {
  skip_if_no_sqlglot()

  # o.* covers one table, and c's columns are written out
  expect_edges(
    extract_lineage("
      SELECT id, region FROM (
        SELECT o.*, c.region FROM orders AS o JOIN customers AS c USING (cust)
      ) AS j
    "),
    c("orders.id -> id", "customers.region -> region")
  )

  # Either table could own id, so both are reported without a column name
  expect_edges(
    extract_lineage("
      WITH j AS (SELECT * FROM orders AS o JOIN customers AS c ON o.k = c.k),
      kept AS (SELECT * FROM j)
      SELECT id FROM kept
    "),
    c("customers.* -> id", "orders.* -> id")
  )
})

test_that("a join key read through SELECT * is an indirect source", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    WITH o AS (SELECT * FROM orders), c AS (SELECT * FROM customers)
    SELECT o.id FROM o JOIN c USING (cust)
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "customers.cust -> id [join]",
    "orders.cust -> id [join]",
    "orders.id -> id [identity]"
  ))
})

test_that("a correlated subquery's outer columns are indirect sources", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT c.name FROM customers AS c
    WHERE EXISTS (SELECT 1 FROM orders AS o WHERE o.customer_id = c.id)
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "customers.id -> name [filter]",
    "customers.name -> name [identity]",
    "orders.customer_id -> name [filter]"
  ))
})

test_that("a filter on a set operation follows column position", {
  skip_if_no_sqlglot()

  # The second branch calls the filtered column something else
  lineage <- extract_lineage("
    SELECT k FROM (
      SELECT id AS k, z FROM a UNION ALL SELECT ident, zed FROM b
    ) AS u WHERE z > 2
  ", include_indirect = TRUE)

  expect_identical(edge_kind_set(lineage), c(
    "a.id -> k [identity]",
    "a.z -> k [filter]",
    "b.ident -> k [identity]",
    "b.zed -> k [filter]"
  ))
})

test_that("a lateral subquery's columns trace to what it selects", {
  skip_if_no_sqlglot()

  expected <- c(
    "orders.cust -> latest [filter]",
    "orders.cust -> id [filter]",
    "orders.id -> id [identity]",
    "pay.oid -> id [filter]",
    "pay.oid -> latest [filter]",
    "pay.paid -> latest [aggregation]"
  )
  queries <- c(
    "SELECT o.id, l.latest FROM orders AS o CROSS JOIN LATERAL (
       SELECT MAX(p.paid) AS latest FROM pay AS p WHERE p.oid = o.cust
     ) AS l",
    "SELECT o.id, l.latest FROM orders AS o CROSS JOIN LATERAL (
       SELECT MAX(p.paid) FROM pay AS p WHERE p.oid = o.cust
     ) AS l(latest)"
  )
  for (sql in queries) {
    lineage <- extract_lineage(sql, dialect = "postgres", include_indirect = TRUE)
    expect_identical(edge_kind_set(lineage), sort(expected))
  }
})

test_that("an unnested column's alias resolves when a schema is supplied", {
  skip_if_no_sqlglot()

  expect_no_warning(
    lineage <- extract_lineage(
      "SELECT id, (SELECT string_agg(x, ',') FROM unnest(tags) AS x) AS tag_list
       FROM posts",
      schema = list(posts = c("id", "tags"))
    )
  )
  expect_edges(lineage, "posts.id -> id")
})

# Named windows --------------------------------------------------------
#
# sqlglot keeps `OVER w` as a bare name, apart from the WINDOW clause that
# says what w is. The Python module fills the definition in; see
# _fill_named_windows()

test_that("a named window traces like the same window written inline", {
  skip_if_no_sqlglot()

  queries <- c(
    inline = "
      SELECT b, SUM(a) OVER (PARTITION BY g ORDER BY id) AS s FROM df",
    named = "
      SELECT b, SUM(a) OVER w AS s FROM df
      WINDOW w AS (PARTITION BY g ORDER BY id)",
    extended_in_over = "
      SELECT b, SUM(a) OVER (w ORDER BY id) AS s FROM df
      WINDOW w AS (PARTITION BY g)",
    extended_by_window = "
      SELECT b, SUM(a) OVER v AS s FROM df
      WINDOW w AS (PARTITION BY g), v AS (w ORDER BY id)",
    extended_before_defined = "
      SELECT b, SUM(a) OVER v AS s FROM df
      WINDOW v AS (w ORDER BY id), w AS (PARTITION BY g)",
    quoted = '
      SELECT b, SUM(a) OVER "by g" AS s FROM df
      WINDOW "by g" AS (PARTITION BY g ORDER BY id)',
    other_case = "
      SELECT b, SUM(a) OVER By_g AS s FROM df
      WINDOW by_G AS (PARTITION BY g ORDER BY id)"
  )
  for (nm in names(queries)) {
    for (schema in list(NULL, list(df = c("id", "g", "a", "b")))) {
      lineage <- extract_lineage(
        queries[[nm]],
        schema = schema, include_indirect = TRUE
      )
      expect_identical(edge_kind_set(lineage), c(
        "df.a -> s [aggregation]",
        "df.b -> b [identity]",
        "df.g -> s [aggregation]",
        "df.id -> b [sort]",
        "df.id -> s [aggregation]"
      ), label = nm)
    }
  }
})

test_that("the frame of a named window counts too", {
  skip_if_no_sqlglot()

  # duckdb takes a column as a frame bound
  lineage <- extract_lineage("
    SELECT SUM(a) OVER w AS s FROM df
    WINDOW w AS (ORDER BY id ROWS BETWEEN n PRECEDING AND CURRENT ROW)
  ")
  expect_edges(lineage, c("df.a -> s", "df.id -> s", "df.n -> s"))
})

test_that("windows defined in terms of each other do not hang", {
  skip_if_no_sqlglot()

  # No database accepts this query
  lineage <- extract_lineage("
    SELECT SUM(a) OVER w AS s FROM df
    WINDOW w AS (v ORDER BY id), v AS (w PARTITION BY g)
  ")
  expect_edges(lineage, c("df.a -> s", "df.g -> s", "df.id -> s"))
})

test_that("a WINDOW clause covers only the query it belongs to", {
  skip_if_no_sqlglot()

  # dbplyr calls the first window win1 in every nested query
  inner <- "SELECT b, SUM(a) OVER win1 AS s FROM df
            WINDOW win1 AS (PARTITION BY g)"
  outer <- "SELECT s, MAX(s) OVER win1 AS m FROM q
            WINDOW win1 AS (ORDER BY b)"
  queries <- c(
    cte = paste("WITH q AS (", inner, ")", outer),
    subquery = sub("FROM q", paste("FROM (", inner, ") AS q"), outer)
  )
  for (nm in names(queries)) {
    lineage <- extract_lineage(queries[[nm]])
    expect_identical(edge_set(lineage), c(
      "df.a -> m", "df.a -> s", "df.b -> m", "df.g -> m", "df.g -> s"
    ), label = nm)
  }
})

test_that("a window definition can hold a query that names its own windows", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT SUM(a) OVER w AS s FROM df
    WINDOW w AS (ORDER BY (
      SELECT MAX(r) FROM (
        SELECT RANK() OVER v AS r FROM other WINDOW v AS (PARTITION BY k)
      ) AS q
    ))
  ")
  expect_edges(lineage, c("df.a -> s", "other.k -> s"))
})

test_that("a named window's names resolve like those in the select list", {
  skip_if_no_sqlglot()

  # y is the alias, in the window and in the filter; t has no such column
  lineage <- extract_lineage("
    SELECT a + 1 AS y, SUM(b) OVER w AS s FROM t WHERE y > 1
    WINDOW w AS (ORDER BY y)
  ", include_indirect = TRUE)
  expect_edges(lineage, c("t.a -> y", "t.a -> s", "t.b -> s"))
  expect_identical(node_columns(lineage, "t"), c("a", "b"))
})

test_that("a named window counts toward the kind of its column", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT g, ROW_NUMBER() OVER w AS place FROM df GROUP BY g
    WINDOW w AS (ORDER BY SUM(a) DESC)
  ")
  expect_identical(edge_kind_set(lineage), c(
    "df.a -> place [aggregation]",
    "df.g -> g [identity]"
  ))
})

test_that("a window that no function uses adds no sort edges", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT b, SUM(a) OVER w AS s FROM df
    WINDOW w AS (PARTITION BY g), spare AS (ORDER BY id)
  ", include_indirect = TRUE)
  expect_edges(lineage, c("df.b -> b", "df.a -> s", "df.g -> s"))
})

test_that("edge labels keep the name of a window", {
  skip_if_no_sqlglot()

  queries <- c(
    "SUM(a) OVER w" = "
      SELECT SUM(a) OVER w AS s FROM df
      WINDOW w AS (PARTITION BY g ORDER BY id)",
    "SUM(a) OVER (w ORDER BY id)" = "
      SELECT s FROM (
        SELECT SUM(a) OVER (w ORDER BY id) AS s FROM df
        WINDOW w AS (PARTITION BY g)
      ) AS q"
  )
  # A subquery in the select list has its WINDOW clause in the label
  subquery <- paste(
    "(SELECT MAX(s) FROM (SELECT SUM(a) OVER w AS s FROM df",
    "WINDOW w AS (PARTITION BY g ORDER BY id)) AS q)"
  )
  queries[[subquery]] <- paste("SELECT", subquery, "AS m")
  for (label in names(queries)) {
    edges <- lineage_edges(extract_lineage(queries[[label]]))
    expect_setequal(edges$source_column, c("a", "g", "id"))
    expect_identical(unique(edges$expression), label)
  }
})

# HAVING and QUALIFY ---------------------------------------------------
#
# sqlglot resolves the names in these two clauses apart from the rest of
# the query and can leave them without a table. The Python module fills
# those in; see _bind_scope() and _resolve_bare_name()

test_that("HAVING filters on Oracle whether or not a schema is known", {
  skip_if_no_sqlglot()

  for (schema in list(NULL, list(df = c("g", "a", "b")))) {
    lineage <- extract_lineage(
      "SELECT g, SUM(a) AS s FROM df GROUP BY g HAVING SUM(b) > 1",
      dialect = "oracle", schema = schema, include_indirect = TRUE
    )
    expect_identical(tolower(edge_kind_set(lineage)), c(
      "df.a -> s [aggregation]",
      "df.b -> g [filter]",
      "df.b -> s [filter]",
      "df.g -> g [identity]",
      "df.g -> s [group_by]"
    ))
  }
})

test_that("a query that cannot be qualified keeps what it names in full", {
  skip_if_no_sqlglot()

  schemas <- list(
    unknown_key = list(df = c("id", "a", "b"), d2 = "id"),
    no_columns = list(df = character())
  )
  sources <- c("df", "df, UNNEST(df.x), UNNEST(df.y)")
  for (nm in names(schemas)) {
    for (source in sources) {
      warnings <- capture_warnings(
        lineage <- extract_lineage(paste("
          SELECT df.id FROM", source, "JOIN d2 USING (k) WHERE df.b > 1
          GROUP BY df.id HAVING MAX(a) > 1
        "), schema = schemas[[nm]], include_indirect = TRUE)
      )
      expect_match(warnings, "Could not fully qualify query", all = FALSE)
      expect_identical(edge_kind_set(lineage), c(
        "df.b -> id [filter]",
        "df.id -> id [group_by]"
      ), label = paste(nm, "from", source))
    }
  }
})

test_that("a USING key in HAVING or QUALIFY stands for both its columns", {
  skip_if_no_sqlglot()

  queries <- list(
    having = list(
      sql = "
        SELECT id, COUNT(*) AS n FROM df JOIN d2 USING (id)
        GROUP BY id HAVING id > 1",
      edges = c(
        "d2.id -> id [identity]",
        "d2.id -> n [filter,group_by,join]",
        "df.id -> id [identity]",
        "df.id -> n [filter,group_by,join]"
      )
    ),
    having_alias = list(
      sql = "
        SELECT id, MAX(id) AS m, COUNT(*) AS n FROM df JOIN d2 USING (id)
        GROUP BY id HAVING m > 1",
      edges = c(
        "d2.id -> id [identity]",
        "d2.id -> m [aggregation]",
        "d2.id -> n [filter,group_by,join]",
        "df.id -> id [identity]",
        "df.id -> m [aggregation]",
        "df.id -> n [filter,group_by,join]"
      )
    ),
    qualify = list(
      sql = "
        SELECT id, df.a FROM df JOIN d2 USING (id)
        QUALIFY ROW_NUMBER() OVER (PARTITION BY id ORDER BY d2.y) = 1",
      edges = c(
        "d2.id -> a [filter,join]",
        "d2.id -> id [identity]",
        "d2.y -> a [filter,sort]",
        "d2.y -> id [filter,sort]",
        "df.a -> a [identity]",
        "df.id -> a [filter,join]",
        "df.id -> id [identity]"
      )
    ),
    qualify_alias = list(
      sql = "
        SELECT id, MAX(id) AS m, COUNT(*) AS n FROM df JOIN d2 USING (id)
        GROUP BY id QUALIFY SUM(m) OVER () > 1",
      edges = c(
        "d2.id -> id [identity]",
        "d2.id -> m [aggregation]",
        "d2.id -> n [filter,group_by,join]",
        "df.id -> id [identity]",
        "df.id -> m [aggregation]",
        "df.id -> n [filter,group_by,join]"
      )
    ),
    not_selected = list(
      sql = "
        SELECT df.a FROM df JOIN d2 USING (id)
        QUALIFY COUNT(*) OVER (PARTITION BY id) > 1",
      edges = c(
        "d2.id -> a [filter,join]",
        "df.a -> a [identity]",
        "df.id -> a [filter,join]"
      )
    )
  )
  for (nm in names(queries)) {
    for (schema in list(NULL, list(df = c("id", "a"), d2 = c("id", "y")))) {
      expect_no_warning(
        lineage <- extract_lineage(
          queries[[nm]]$sql,
          schema = schema, include_indirect = TRUE
        )
      )
      expect_identical(edge_kind_set(lineage), queries[[nm]]$edges, label = nm)
    }
  }
})

test_that("a USING key belongs only to the tables its join merges", {
  skip_if_no_sqlglot()

  queries <- list(
    semi_join = list(
      sql = "
        SELECT a FROM df SEMI JOIN d2 USING (id)
        QUALIFY COUNT(*) OVER (PARTITION BY id) > 1",
      schema = list(df = c("id", "a")),
      edges = c(
        "d2.id -> a [join]",
        "df.a -> a [identity]",
        "df.id -> a [filter,join]"
      )
    ),
    nested_join = list(
      sql = "
        SELECT t.w FROM (
          SELECT g, t.x FROM df JOIN d2 AS t USING (g)
        ) AS q JOIN d3 AS t ON q.x = t.k
        QUALIFY COUNT(*) OVER (PARTITION BY g) > 1",
      edges = c(
        "d2.g -> w [filter,join]",
        "d2.x -> w [join]",
        "d3.k -> w [join]",
        "d3.w -> w [identity]",
        "df.g -> w [filter,join]"
      )
    ),
    # Only the schema says that id comes from df, not from d3
    join_in_between = list(
      sql = "
        SELECT d3.w FROM df JOIN d3 ON df.g = d3.k JOIN d2 USING (id)
        QUALIFY COUNT(*) OVER (PARTITION BY id) > 1",
      schema = list(df = c("id", "g")),
      edges = c(
        "d2.id -> w [filter,join]",
        "d3.k -> w [join]",
        "d3.w -> w [identity]",
        "df.g -> w [join]",
        "df.id -> w [filter,join]"
      )
    ),
    # Without one, sqlglot takes the table joined last
    unknown_left = list(
      sql = "
        SELECT d3.w FROM df JOIN d2 ON df.g = d2.k JOIN d3 USING (id)
        QUALIFY COUNT(*) OVER (PARTITION BY id) > 1",
      edges = c(
        "d2.id -> w [filter,join]",
        "d2.k -> w [join]",
        "d3.id -> w [filter,join]",
        "d3.w -> w [identity]",
        "df.g -> w [join]"
      )
    ),
    subquery = list(
      sql = "
        SELECT (SELECT MAX(id) FROM d3 JOIN d4 USING (id)) AS m, m + 1 AS k
        FROM df JOIN d2 USING (id)",
      edges = c(
        "d2.id -> k [join]",
        "d2.id -> m [join]",
        "d3.id -> k [transformation]",
        "d3.id -> m [aggregation]",
        "d4.id -> k [transformation]",
        "d4.id -> m [aggregation]",
        "df.id -> k [join]",
        "df.id -> m [join]"
      )
    )
  )
  for (nm in names(queries)) {
    query <- queries[[nm]]
    lineage <- extract_lineage(
      query$sql,
      schema = query$schema, include_indirect = TRUE
    )
    expect_identical(edge_kind_set(lineage), query$edges, label = nm)
  }
})

test_that("a USING key read through SELECT * stands for both its columns", {
  skip_if_no_sqlglot()

  queries <- list(
    selected = list(
      sql = "
        SELECT id AS r, 1 AS n FROM (
          SELECT * FROM df JOIN d2 USING (id) ORDER BY id
        ) AS q",
      edges = c(
        "d2.id -> n [join,sort]",
        "d2.id -> r [transformation]",
        "df.id -> n [join,sort]",
        "df.id -> r [transformation]"
      )
    ),
    filtered = list(
      sql = "
        SELECT COUNT(*) AS n FROM (SELECT * FROM df JOIN d2 USING (id)) AS q
        WHERE id > 1",
      edges = c("d2.id -> n [filter,join]", "df.id -> n [filter,join]")
    ),
    in_parentheses = list(
      sql = "
        SELECT id AS r, 1 AS n FROM (
          SELECT * FROM (df JOIN d2 USING (id)) JOIN d3 USING (id)
        ) AS q",
      edges = c(
        "d2.id -> n [join]",
        "d2.id -> r [transformation]",
        "d3.id -> n [join]",
        "d3.id -> r [transformation]",
        "df.id -> n [join]",
        "df.id -> r [transformation]"
      )
    )
  )
  schemas <- list(
    NULL,
    list(df = c("id", "a")),
    list(d2 = c("id", "y"), d3 = c("id", "z"))
  )
  for (nm in names(queries)) {
    for (schema in schemas) {
      lineage <- extract_lineage(
        queries[[nm]]$sql,
        schema = schema, include_indirect = TRUE
      )
      expect_identical(edge_kind_set(lineage), queries[[nm]]$edges, label = nm)
    }
  }

  # A star of one table passes on the key of that table alone
  lineage <- extract_lineage("
    SELECT id AS r FROM (SELECT df.* FROM df JOIN d2 USING (id)) AS q
  ")
  expect_identical(edge_kind_set(lineage), "df.id -> r [identity]")
})

test_that("a USING key names every table that could be its left side", {
  skip_if_no_sqlglot()

  sql <- "
    SELECT x FROM (
      SELECT * FROM df JOIN d2 ON df.a = d2.k JOIN d3 USING (x)
    ) AS q"
  # Nothing says that any of them has an x
  expect_edges(
    extract_lineage(sql),
    c("d2.* -> x", "d3.* -> x", "df.* -> x")
  )
  expect_edges(
    extract_lineage(sql, schema = list(d3 = c("x", "z"))),
    c("d2.x -> x", "d3.x -> x", "df.x -> x")
  )
  expect_edges(
    extract_lineage(sql, schema = list(d3 = c("x", "z"), df = c("a", "x"))),
    c("d3.x -> x", "df.x -> x")
  )
})

test_that("a USING key leaves out a table whose schema lacks it", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT df.a FROM df JOIN d2 USING (id) GROUP BY df.a HAVING MAX(id) > 1
  ", schema = list(d2 = "k"), include_indirect = TRUE)
  expect_identical(edge_kind_set(lineage), c(
    "d2.id -> a [join]",
    "df.a -> a [identity]",
    "df.id -> a [filter,join]"
  ))

  expect_edges(
    extract_lineage("
      SELECT id AS r FROM (
        SELECT DISTINCT ON (g) * FROM df JOIN d2 USING (id) JOIN d3 USING (g)
      ) AS q
    ", schema = list(d2 = c("id", "y"))),
    c("d2.id -> r", "df.id -> r")
  )
})

test_that("QUALIFY filters like a WHERE around the same query", {
  skip_if_no_sqlglot()

  queries <- c(
    where = "
      SELECT id, a FROM (
        SELECT id, a, ROW_NUMBER() OVER (PARTITION BY g ORDER BY b) AS n FROM df
      ) AS q
      WHERE n = 1",
    qualify = "
      SELECT id, a FROM df
      QUALIFY ROW_NUMBER() OVER (PARTITION BY g ORDER BY b) = 1",
    named_window = "
      SELECT id, a FROM df
      WINDOW w AS (PARTITION BY g ORDER BY b)
      QUALIFY ROW_NUMBER() OVER w = 1",
    in_cte = "
      WITH q AS (
        SELECT id, a FROM df
        QUALIFY ROW_NUMBER() OVER (PARTITION BY g ORDER BY b) = 1
      )
      SELECT id, a FROM q",
    over_cte = "
      WITH q AS (SELECT id, a, g AS k, b AS v FROM df)
      SELECT id, a FROM q
      QUALIFY ROW_NUMBER() OVER (PARTITION BY k ORDER BY v) = 1"
  )
  for (nm in names(queries)) {
    for (schema in list(NULL, list(df = c("id", "g", "a", "b")))) {
      lineage <- extract_lineage(
        queries[[nm]],
        schema = schema, include_indirect = TRUE
      )
      expect_identical(edge_kind_set(lineage), c(
        "df.a -> a [identity]",
        "df.b -> a [filter,sort]",
        "df.b -> id [filter,sort]",
        "df.g -> a [filter]",
        "df.g -> id [filter]",
        "df.id -> id [identity]"
      ), label = nm)
    }
  }
  expect_edges(
    extract_lineage(queries[["qualify"]]),
    c("df.a -> a", "df.id -> id")
  )
})

test_that("HAVING and QUALIFY can name an output column", {
  skip_if_no_sqlglot()

  # Oracle takes an alias in QUALIFY, but not in HAVING
  queries <- list(
    having = list(
      sql = "SELECT g, SUM(a) AS s FROM df GROUP BY g HAVING s > 1",
      dialects = c("duckdb", "snowflake", "bigquery"),
      edges = c(
        "df.a -> g [filter]",
        "df.a -> s [aggregation]",
        "df.g -> g [identity]",
        "df.g -> s [group_by]"
      )
    ),
    qualify = list(
      sql = "
        SELECT id, ROW_NUMBER() OVER (PARTITION BY g ORDER BY b) AS n FROM df
        QUALIFY n = 1",
      dialects = c("duckdb", "snowflake", "bigquery", "oracle"),
      edges = c(
        "df.b -> id [filter,sort]",
        "df.b -> n [transformation]",
        "df.g -> id [filter]",
        "df.g -> n [transformation]",
        "df.id -> id [identity]"
      )
    ),
    qualify_aggregate = list(
      sql = "
        SELECT g, SUM(a) AS s FROM df GROUP BY g
        QUALIFY SUM(s) OVER () > 1",
      dialects = c("duckdb", "snowflake", "oracle"),
      edges = c(
        "df.a -> g [filter]",
        "df.a -> s [aggregation]",
        "df.g -> g [identity]",
        "df.g -> s [group_by]"
      )
    )
  )
  for (nm in names(queries)) {
    query <- queries[[nm]]
    for (dialect in query$dialects) {
      for (schema in list(NULL, list(df = c("id", "g", "a", "b")))) {
        lineage <- extract_lineage(
          query$sql,
          dialect = dialect, schema = schema, include_indirect = TRUE
        )
        expect_identical(
          tolower(edge_kind_set(lineage)), query$edges,
          label = paste(nm, "on", dialect)
        )
      }
    }
  }

  # In a subquery the name is not the outer query's g
  for (dialect in queries$qualify$dialects) {
    lineage <- extract_lineage(
      "SELECT id FROM df WHERE EXISTS (
         SELECT UPPER(x) AS g FROM d2 QUALIFY g = MAX(g) OVER ()
       )",
      dialect = dialect,
      schema = list(df = c("id", "g"), d2 = "x"), include_indirect = TRUE
    )
    expect_identical(tolower(edge_kind_set(lineage)), c(
      "d2.x -> id [filter]",
      "df.id -> id [identity]"
    ), label = dialect)
  }
})

test_that("a column the query has already read beats an alias in QUALIFY", {
  skip_if_no_sqlglot()

  lineage <- extract_lineage("
    SELECT id, a + 1 AS c, UPPER(g) AS a FROM df
    QUALIFY MAX(a) OVER (PARTITION BY id) > 1
  ", include_indirect = TRUE)
  edges <- lineage_edges(lineage)
  expect_setequal(
    edges$source_column[edges$transformation == "filter"],
    c("a", "id")
  )
})

# ORDER BY -------------------------------------------------------------
#
# sqlglot leaves a name in ORDER BY without a table if the query also
# selects a column of that name; see _sorts_by_output()

test_that("sorting by a selected column makes it an indirect source", {
  skip_if_no_sqlglot()

  plain <- c(
    "df.a -> a [identity]",
    "df.a -> id [sort]",
    "df.id -> id [identity]"
  )
  computed <- c(
    "df.a -> id [sort]",
    "df.a -> m [transformation]",
    "df.b -> id [sort]",
    "df.b -> m [transformation]",
    "df.id -> id [identity]"
  )
  grouped <- c(
    "df.a -> g [sort]",
    "df.a -> s [aggregation]",
    "df.g -> g [identity]",
    "df.g -> s [group_by]"
  )
  queries <- list(
    "SELECT id, a FROM df ORDER BY a" = plain,
    "SELECT id, a FROM df ORDER BY (a) DESC NULLS LAST" = plain,
    "SELECT id, a FROM df ORDER BY 2 DESC" = plain,
    "SELECT id, a FROM df ORDER BY COALESCE(a, 0)" = plain,
    "WITH q AS (SELECT id, a FROM df ORDER BY a LIMIT 3) SELECT * FROM q" = plain,
    "SELECT id, a + b AS m FROM df ORDER BY m" = computed,
    "SELECT id, a + b AS m FROM df ORDER BY ABS(m)" = computed,
    "SELECT id, a + b AS m FROM df ORDER BY RANK() OVER (ORDER BY m)" = computed,
    "SELECT g, SUM(a) AS s FROM df GROUP BY g ORDER BY s DESC" = grouped,
    "SELECT g, SUM(a) AS s FROM df GROUP BY g ORDER BY SUM(a)" = grouped,
    "SELECT g, SUM(a) AS s FROM df GROUP BY g ORDER BY s + 1" = grouped,
    "SELECT g, SUM(a) AS s FROM df GROUP BY g ORDER BY g, 2" = c(
      "df.a -> g [sort]",
      "df.a -> s [aggregation]",
      "df.g -> g [identity]",
      "df.g -> s [group_by,sort]"
    ),
    "SELECT id, df.a FROM df JOIN d2 USING (id) ORDER BY id" = c(
      "d2.id -> a [join,sort]",
      "d2.id -> id [identity]",
      "df.a -> a [identity]",
      "df.id -> a [join,sort]",
      "df.id -> id [identity]"
    )
  )
  known <- list(df = c("id", "g", "a", "b"), d2 = c("id", "x", "y"))
  for (query in names(queries)) {
    for (schema in list(NULL, known)) {
      lineage <- extract_lineage(query, schema = schema, include_indirect = TRUE)
      expect_identical(edge_kind_set(lineage), queries[[query]], label = query)
    }
  }
})

test_that("sorting a set operation uses the columns of every branch", {
  skip_if_no_sqlglot()

  queries <- list(
    "SELECT id, a FROM df UNION ALL SELECT id, x FROM d2 ORDER BY a" = c(
      "d2.id -> id [identity]",
      "d2.x -> a [identity]",
      "d2.x -> id [sort]",
      "df.a -> a [identity]",
      "df.a -> id [sort]",
      "df.id -> id [identity]"
    ),
    # sqlglot can take x for a column of df
    "SELECT id FROM df WHERE a IN (
       SELECT x FROM d2 UNION SELECT y FROM d2 ORDER BY x LIMIT 3
     )" = c(
      "d2.x -> id [sort]",
      "d2.y -> id [sort]",
      "df.a -> id [filter]",
      "df.id -> id [identity]"
    )
  )
  known <- list(df = c("id", "g", "a", "b"), d2 = c("id", "x", "y"))
  for (query in names(queries)) {
    for (schema in list(NULL, known)) {
      lineage <- extract_lineage(query, schema = schema, include_indirect = TRUE)
      expect_identical(edge_kind_set(lineage), queries[[query]], label = query)
    }
  }
})

test_that("a sort name that a table and the query share follows the dialect", {
  skip_if_no_sqlglot()

  sorted_by <- function(order_by, dialect, schema = list(df = c("id", "a", "b"))) {
    lineage <- extract_lineage(
      paste("SELECT id, b AS a FROM df ORDER BY", order_by),
      dialect = dialect, schema = schema, include_indirect = TRUE
    )
    edges <- lineage_edges(lineage)
    tolower(unique(edges$source_column[edges$transformation == "sort"]))
  }
  column_first <- c(
    "duckdb", "postgres", "redshift", "mysql", "sqlite", "snowflake", "tsql"
  )
  output_first <- c(
    "bigquery", "clickhouse", "databricks", "hive", "presto", "spark", "trino"
  )
  for (dialect in c(column_first, output_first)) {
    expect_identical(sorted_by("a", dialect), "b", label = dialect)
    expect_identical(sorted_by("(a) DESC", dialect), "b", label = dialect)
  }
  for (dialect in column_first) {
    expect_identical(sorted_by("ABS(a)", dialect), "a", label = dialect)
  }
  for (dialect in output_first) {
    expect_identical(sorted_by("ABS(a)", dialect), "b", label = dialect)
  }

  # Without a schema, reading a elsewhere shows that the table has it
  expect_identical(sorted_by("ABS(a)", "duckdb", schema = NULL), "b")
  lineage <- extract_lineage(
    "SELECT a + 1 AS c, b AS a FROM df ORDER BY ABS(a)",
    include_indirect = TRUE
  )
  expect_identical(edge_kind_set(lineage), c(
    "df.a -> a [sort]",
    "df.a -> c [transformation]",
    "df.b -> a [identity]"
  ))
})

test_that("a join condition never names an output column", {
  skip_if_no_sqlglot()

  # m is a column that the schema leaves out
  lineage <- extract_lineage(
    "SELECT t.id, t.a AS m FROM df AS t JOIN d2 ON t.id = m",
    schema = list(df = c("id", "a"), d2 = "id"), include_indirect = TRUE
  )
  expect_identical(edge_kind_set(lineage), c(
    "df.a -> m [identity]",
    "df.id -> id [identity]",
    "df.id -> m [join]"
  ))
})
