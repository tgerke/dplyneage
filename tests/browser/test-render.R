test_that("the example graph mounts through React Flow with every node and edge", {
  page <- local_widget_page(lineage_example())
  node_ids <- vapply(page$x$nodes, function(n) n$id, "")
  edge_ids <- vapply(page$x$edges, function(e) e$id, "")

  expect_setequal(unlist(js(page, "__t.all('.react-flow__node').map(function(n) { return n.dataset.id; })")), node_ids)
  expect_setequal(unlist(js(page, "__t.all('.react-flow__edge').map(function(g) { return g.dataset.id; })")), edge_ids)
  expect_false(js(page, "document.body.innerText.includes('static SVG')"))
  expect_identical(page$problems$seen, character())
})

test_that("each node shows its label and one row of handles per column", {
  page <- local_widget_page(lineage_example())
  for (node in page$x$nodes) {
    card <- sprintf("__t.card(%s)", q(node$id))
    expect_identical(js(page, paste0(card, ".firstElementChild.innerText")), node$data$label)
    rows <- unlist(js(page, paste0(
      "Array.prototype.map.call(", card, ".lastElementChild.children, function(r) { return r.innerText; })"
    )))
    expect_identical(rows, unlist(node$data$columns))
    expect_equal(
      js(page, paste0(card, ".querySelectorAll('.react-flow__handle.source').length")),
      length(node$data$columns)
    )
    expect_equal(
      js(page, paste0(card, ".querySelectorAll('.react-flow__handle.target').length")),
      length(node$data$columns)
    )
  }
})

test_that("edge labels render once per labelled edge", {
  page <- local_widget_page(lineage_example())
  labels <- unlist(lapply(page$x$edges, function(e) e$label))
  expect_gt(length(labels), 0)
  expect_setequal(
    unlist(js(page, "__t.all('.react-flow__edgelabel-renderer > div').map(function(d) { return d.innerText; })")),
    labels
  )
})

test_that("the legend names the node types and edge kinds in the graph", {
  page <- local_widget_page(lineage_example())
  expect_identical(unlist(js(page, "__t.legend()")), c("Source", "Target", "Direct"))

  page <- local_widget_page(rich_widget())
  expect_identical(unlist(js(page, "__t.legend()")), c("Source", "Target", "Direct", "Indirect"))
})

test_that("an indirect source is drawn once per table, into its header", {
  page <- local_widget_page(indirect_widget())
  indirect <- Filter(function(e) !is.null(e$style$strokeDasharray), page$x$edges)
  expect_length(indirect, 6)

  dashed <- unlist(js(page, "__t.all('.react-flow__edge').filter(function(g) {
    return getComputedStyle(g.querySelector('.react-flow__edge-path')).strokeDasharray !== 'none';
  }).map(function(g) { return g.dataset.id; })"))
  expect_setequal(dashed, c(
    edge_id(page$x, "orders", "region")[[1]],
    edge_id(page$x, "orders", "day")[[1]]
  ))

  # The payload keeps one edge per output column; only the drawing merges
  expect_equal(js(page, "document.querySelectorAll('.react-flow__edge').length"), 5)
  expect_length(page$x$edges, 9)
  expect_identical(
    js(page, sprintf("__t.handle('output', %s, 'target').parentElement.innerText", q(table_handle))),
    "output"
  )
  # A table nothing indirect points at gets no handle on its header
  expect_true(js(page, sprintf("__t.handle('orders', %s, 'target') === undefined", q(table_handle))))
})

# Dashes are counted from the start of a path. Edges that meet at one handle
# share their last stretch, and unless they agree there the gaps fill in and
# the line looks solid.
test_that("dashed edges into one header line up where they overlap", {
  page <- local_widget_page(indirect_widget())
  ends <- vapply(c("region", "day"), function(column) {
    js(page, sprintf("(function(p) {
      var pattern = parseFloat(getComputedStyle(p).strokeDashoffset) + p.getTotalLength();
      return pattern %% 10;
    })(__t.path(%s))", q(edge_id(page$x, "orders", column)[[1]])))
  }, numeric(1))
  # 6 on, 4 off: a pattern position of 6 is the end of a dash
  expect_equal(unname(ends), c(6, 6), tolerance = 0.01)
})

test_that("only indirect edges are dashed", {
  page <- local_widget_page(rich_widget())
  for (edge in drawn_edges(page$x)) {
    dashes <- if (is.null(edge$style$strokeDasharray)) "none" else "6px, 4px"
    expect_identical(edge_dashes(page, edge$id), dashes, label = edge$id)
  }

  # React Flow's `animated` dashes an edge too, so aggregations must not set it
  page <- local_widget_page(aggregation_widget())
  kinds <- vapply(page$x$edges, function(e) e$data$transformation, "")
  expect_setequal(kinds, c("identity", "aggregation"))
  for (edge in page$x$edges) {
    expect_identical(edge_dashes(page, edge$id), "none", label = edge$id)
  }
})

test_that("a hand-built edge can still ask for moving dashes", {
  example <- lineage_example()$x
  example$edges[[1]]$animated <- TRUE
  example$edges[[2]]$animated <- TRUE
  example$edges[[2]]$style$strokeDasharray <- "8 2"
  page <- local_widget_page(lineage_flow(example$nodes, example$edges))
  ids <- vapply(example$edges, function(e) e$id, "")
  expect_identical(edge_dashes(page, ids[[1]]), "5px")
  expect_identical(edge_dashes(page, ids[[2]]), "8px, 2px")
  expect_identical(edge_dashes(page, ids[[3]]), "none")

  # React Flow moves dashes from an offset of 10 to the edge's own offset, so
  # any other than 0 would leave them jumping or running backward
  offsets <- js(page, sprintf("%s.map(function(id) {
    var motion = __t.path(id).getAnimations()[0];
    motion.pause();
    return [0, 250].map(function(ms) {
      motion.currentTime = ms;
      return parseFloat(getComputedStyle(__t.path(id)).strokeDashoffset);
    });
  })", q(ids[1:2])))
  expect_equal(lapply(offsets, unlist), list(c(10, 5), c(10, 5)))
})

test_that("legend, minimap, and the search and export buttons follow their options", {
  page <- local_widget_page(lineage_example())
  expect_false(is.null(js(page, "__t.legend()")))
  expect_equal(js(page, "__t.all('.react-flow__minimap').length"), 0)
  expect_equal(js(page, "__t.all('.react-flow__controls button[title=\"Download PNG\"]').length"), 1)
  expect_equal(js(page, "__t.all('.react-flow__controls button[title=\"Find a column\"]').length"), 1)

  example <- lineage_example()$x
  page <- local_widget_page(
    lineage_flow(
      example$nodes, example$edges,
      legend = FALSE, minimap = TRUE, export_button = FALSE, search_button = FALSE
    )
  )
  expect_null(js(page, "__t.legend()"))
  expect_equal(js(page, "__t.all('.react-flow__minimap').length"), 1)
  expect_equal(js(page, "__t.all('.react-flow__controls button[title=\"Download PNG\"]').length"), 0)
  expect_equal(js(page, "__t.all('.react-flow__controls button[title=\"Find a column\"]').length"), 0)
})

test_that("no line runs into a column it has nothing to do with", {
  page <- local_widget_page(growing_widget())

  # id and its three neighbors go one row up, and each would otherwise leave
  # orders where the next one enters output
  expect_lines_apart(page)
  expect_edges_on_handles(page)
})

test_that("no line runs through a label", {
  # The target sits as far below its source as a label sits above its line
  page <- local_widget_page(lineage_flow(
    list(
      create_table_node("orders", "amount"),
      create_table_node("summary", "total", x = 400, y = 10, table_type = "target")
    ),
    list(create_column_edge("orders", "amount", "summary", "total", label = "sum(amount)"))
  ))
  label <- js(page, "(function() {
    var text = document.querySelector('.react-flow__edgelabel-renderer > div').getBoundingClientRect();
    var canvas = document.querySelector('.react-flow__viewport').getBoundingClientRect();
    return (text.top + text.height / 2 - canvas.top) / __t.zoom();
  })()")
  line <- drawn_lines(page)[[1]]

  expect_equal(line$to - label, 10, tolerance = 0.05)
  expect_gt(abs(line$from - label), 6)
})

test_that("tables joined by straight lines are left level", {
  skip_if_not_installed("dplyr")
  skip_if_not_installed("dbplyr", "2.5.0")
  lineage <- dbplyr::tbl_lazy(data.frame(id = 1L, name = "x"), name = "people") |>
    dplyr::filter(id > 0) |>
    extract_lineage(engine = "r")
  page <- local_widget_page(lineage_flow(lineage))

  expect_identical(js(page, "__t.position('people').y"), js(page, "__t.position('output').y"))
})

test_that("a line that skips a table turns after it, not behind it", {
  page <- local_widget_page(skipping_widget())

  behind <- js(page, "(function() {
    var middle = __t.position('daily').x;
    return { from: middle, to: middle + __t.node('daily').offsetWidth };
  })()")
  skipping <- Filter(
    function(line) line$source == "orders" && line$target == "report" && abs(line$from - line$to) > 1,
    drawn_lines(page)
  )
  expect_gt(length(skipping), 0)
  for (line in skipping) expect_gt(line$turn, behind$to)
  expect_lines_apart(page)
})
