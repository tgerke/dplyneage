viewport <- "document.querySelector('.react-flow__viewport').style.transform"

click_fold <- function(page, node) {
  mouse_click(page, js(page, sprintf("__t.center(__t.foldRow(%s))", q(node))))
}

# Edges follow a fold a frame or two later, once the new rows are measured
wait_for_edges <- function(page) {
  wait_stable(page, "__t.all('.react-flow__edge-path').map(function(p) { return p.getAttribute('d'); }).join()")
}

fold_text <- function(node) sprintf("__t.foldRow(%s).innerText", q(node))

test_that("a long table opens with its unchanged columns in one row", {
  page <- local_widget_page(folding_widget(), folded = folds)

  # Still there: a join key, a renamed column, and one that computes another
  expect_identical(unlist(js(page, "__t.rows('dm')")), c("3 unchanged", "id", "arm", "age"))
  # Still there: a rename, computed columns, and n(), which has no source
  expect_identical(
    unlist(js(page, "__t.rows('output')")),
    c("4 unchanged", "trt", "older", "dose", "n_doses")
  )
  # Two columns: too short to fold
  expect_setequal(js(page, "__t.rows('ex')"), c("id", "dose"))

  expect_edges_on_handles(page)
  expect_identical(page$problems$seen, character())
})

test_that("tables only fold past fold_over", {
  page <- local_widget_page(folding_widget(fold_over = 6), folded = folds["output"])
  expect_length(js(page, "__t.rows('dm')"), 6)
  expect_length(js(page, "__t.rows('output')"), 5)

  page <- local_widget_page(folding_widget(fold_over = Inf))
  expect_equal(js(page, "__t.all('.react-flow__node [aria-expanded]').length"), 0)
  expect_length(js(page, "__t.rows('output')"), 8)
  expect_edges_on_handles(page)
})

test_that("folding closes the gap between tables and keeps the layers centered", {
  page <- local_widget_page(folding_widget(), folded = folds)
  boxes <- js(page, "['dm', 'ex', 'output'].map(function(id) {
    var height = __t.node(id).offsetHeight;
    var y = __t.position(id).y;
    return { top: y, bottom: y + height };
  })")
  names(boxes) <- c("dm", "ex", "output")
  # R allows 44px for a header that renders at 37px, hence the slack
  expect_gt(boxes$ex$top - boxes$dm$bottom, 50)
  expect_lt(boxes$ex$top - boxes$dm$bottom, 80)
  # Centered, give or take the half row that keeps lines off each other's rows
  middles <- c(boxes$dm$top + boxes$ex$bottom, boxes$output$top + boxes$output$bottom) / 2
  expect_lt(abs(diff(middles)), 20)
})

test_that("a click opens a fold in place and pushes the tables below it down", {
  page <- local_widget_page(folding_widget(), folded = folds)
  view <- js(page, viewport)
  before <- js(page, "['dm', 'ex', 'output'].map(function(id) { return __t.position(id).y; })")

  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 7")
  expect_identical(
    unlist(js(page, "__t.rows('dm')")),
    c("Fold 3 unchanged", "id", "sex", "race", "site", "arm", "age")
  )
  # Three rows of 33px; dm itself, the other layer, and the viewport stay put
  after <- js(page, "['dm', 'ex', 'output'].map(function(id) { return __t.position(id).y; })")
  expect_equal(unlist(after) - unlist(before), c(0, 99, 0))
  expect_identical(js(page, viewport), view)

  # output is still folded, so the three opened columns meet at its fold row
  wait_for_edges(page)
  expect_edges_on_handles(page, folds["output"])

  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 4")
  expect_identical(
    js(page, "['dm', 'ex', 'output'].map(function(id) { return __t.position(id).y; })"),
    before
  )
  wait_for_edges(page)
  expect_edges_on_handles(page)
  expect_identical(page$problems$seen, character())
})

test_that("lines stay apart whichever folds are open", {
  page <- local_widget_page(folding_widget(), folded = folds)
  expect_lines_apart(page)

  opened <- page$folded
  for (table in names(page$folded)) {
    click_fold(page, table)
    wait_for_edges(page)
    opened[[table]] <- NULL
    expect_lines_apart(page, opened)
  }
})

test_that("a fold opens from the keyboard", {
  page <- local_widget_page(folding_widget(), folded = folds)
  expect_identical(js(page, "__t.foldRow('dm').getAttribute('aria-expanded')"), "false")

  js(page, "__t.foldRow('dm').focus(); true")
  press_key(page, "Enter")
  expect_eventually(page, "__t.foldRow('dm').getAttribute('aria-expanded') === 'true'")
  expect_length(js(page, "__t.rows('dm')"), 7)

  press_key(page, " ")
  expect_eventually(page, "__t.foldRow('dm').getAttribute('aria-expanded') === 'false'")
})

test_that("holding a key down opens a fold once", {
  page <- local_widget_page(folding_widget(), folded = folds)
  js(page, "window.__flips = 0;
    new MutationObserver(function(records) { window.__flips += records.length; })
      .observe(__t.foldRow('dm'), { attributes: true, attributeFilter: ['aria-expanded'] });
    __t.foldRow('dm').focus(); true")
  for (i in 1:5) {
    page$b$Input$dispatchKeyEvent(
      type = "keyDown", key = " ", code = "Space", windowsVirtualKeyCode = 32, autoRepeat = i > 1
    )
  }
  expect_eventually(page, "__t.rows('dm').length === 7")
  Sys.sleep(0.2)
  expect_equal(js(page, "window.__flips"), 1)
})

# A click leaves the focus on the fold row, so the keyboard can close it while
# the pointer is on something that goes away with it
test_that("closing a fold lets go of a row or an edge under the pointer", {
  page <- local_widget_page(folding_widget(), folded = folds)
  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 7")
  other <- sprintf("__t.path(%s).style.opacity", q(edge_id(page$x, "dm", "arm")))

  hover_column(page, "dm", "site")
  expect_eventually(page, paste(other, "=== '0.3'"))
  press_key(page, "Enter")
  expect_eventually(page, "__t.rows('dm').length === 4")
  mouse_move(page, pane_corner(page))
  expect_eventually(page, paste(other, "=== ''"))

  press_key(page, "Enter")
  expect_eventually(page, "__t.rows('dm').length === 7")
  race <- q(edge_id(page$x, "dm", "race"))
  wait_for_edges(page)
  mouse_move(page, js(page, sprintf("__t.pointOn(%s, 0.04)", race)))
  expect_eventually(page, "/race/.test(__t.hoverCard())")
  press_key(page, "Enter")
  expect_eventually(page, "__t.rows('dm').length === 4")
  mouse_move(page, pane_corner(page))
  expect_eventually(page, "__t.hoverCard() === null")
})

# A plain JavaScript object already has a constructor, so a lookup by table
# name can find something that was never put there
test_that("a table can be named like a JavaScript built-in", {
  columns <- c("id", "sex", "race")
  edges <- lapply(columns, function(column) {
    edge <- create_column_edge("constructor", column, "valueOf", column)
    edge$data <- list(transformation = "identity")
    edge
  })
  nodes <- list(
    create_table_node("constructor", columns),
    create_table_node("valueOf", columns, x = 400, table_type = "target")
  )
  page <- local_widget_page(lineage_flow(nodes, edges))
  expect_edges_on_handles(page)

  page <- local_widget_page(
    lineage_flow(nodes, edges, fold_over = 2),
    folded = list(constructor = columns, valueOf = columns)
  )
  click_fold(page, "constructor")
  expect_eventually(page, "__t.rows('constructor').length === 4")
  expect_identical(page$problems$seen, character())
})

test_that("a fold row stands in for its columns in a trace", {
  page <- local_widget_page(folding_widget(), folded = folds)
  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 7")
  click_column(page, "dm", "sex")

  # output.sex is folded away: its row names it and stays lit
  expect_eventually(page, paste(fold_text("output"), "=== 'sex + 3 unchanged'"))
  expect_identical(js(page, "__t.foldRow('output').style.opacity"), "1")
  expect_identical(js(page, "__t.row('output', 'trt').style.opacity"), "0.35")

  # So does the traced column's own row, once its table is folded again
  click_fold(page, "dm")
  expect_eventually(page, paste(fold_text("dm"), "=== 'sex + 2 unchanged'"))
  mouse_move(page, pane_corner(page))
  expect_eventually(page, sprintf(
    "getComputedStyle(__t.foldRow('dm')).backgroundColor === %s", q(selected_row)
  ))
  # and the one line between the folds is lit while the others dim
  shared <- edge_id(page$x, "dm", "sex", "sex")
  expect_identical(js(page, sprintf("__t.path(%s).style.opacity", q(shared))), "")
  expect_identical(js(page, sprintf("__t.path(%s).style.opacity", q(edge_id(page$x, "dm", "arm")))), "0.15")

  press_escape(page)
  expect_eventually(page, paste(fold_text("dm"), "=== '3 unchanged'"))

  # trt comes from arm, so nothing folded is in its trace
  click_column(page, "output", "trt")
  expect_eventually(page, "__t.foldRow('output').style.opacity === '0.35'")
  expect_identical(js(page, "__t.foldRow('dm').style.opacity"), "0.35")
})

test_that("a trace through several folded columns counts them", {
  page <- local_widget_page(folding_widget(fold_over = 6), folded = folds["output"])
  # The join key reaches every output column, folded or not
  click_column(page, "dm", "id")
  expect_eventually(page, "__t.card('ex').style.opacity === '0.3'")
  expect_identical(js(page, fold_text("output")), "4 unchanged")
  expect_identical(js(page, "__t.foldRow('output').style.opacity"), "1")
})

test_that("hovering a fold row lights its edges and lists its columns", {
  page <- local_widget_page(folding_widget(), folded = folds)
  shared <- edge_id(page$x, "dm", "sex", "sex")
  other <- edge_id(page$x, "dm", "arm")

  mouse_move(page, js(page, "__t.center(__t.foldRow('dm'))"))
  expect_eventually(page, "__t.hoverCard() !== null")
  expect_identical(
    strsplit(js(page, "__t.hoverCard()"), "\n")[[1]],
    c("3 unchanged", "sex, race, site")
  )
  expect_identical(js(page, sprintf("__t.path(%s).style.stroke", q(shared))), amber)
  expect_identical(js(page, sprintf("__t.path(%s).style.opacity", q(other))), "0.3")

  # The merged edge names the columns it stands for
  mouse_move(page, pane_corner(page))
  expect_eventually(page, "__t.hoverCard() === null")
  mouse_move(page, js(page, sprintf("__t.pointOn(%s, 0.05)", q(shared))))
  expect_eventually(page, "__t.hoverCard() !== null")
  expect_identical(
    tolower(strsplit(js(page, "__t.hoverCard()"), "\n")[[1]]),
    c("identity", "sex, race, site")
  )

  # An open fold still shows which edges it holds, but has no names to list
  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 7 && __t.hoverCard() === null")
  expect_identical(js(page, sprintf("__t.path(%s).style.stroke", q(shared))), amber)
  expect_identical(js(page, sprintf("__t.path(%s).style.opacity", q(other))), "0.3")
})

test_that("Shiny hears about traced columns, never about folds", {
  page <- local_widget_page(
    folding_widget(),
    folded = folds,
    before_load = "
      window.__shiny = [];
      window.Shiny = { setInputValue: function(name, value) { window.__shiny.push(value); } };
    "
  )
  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 7")
  expect_identical(js(page, "window.__shiny"), list(NULL))

  click_column(page, "dm", "sex")
  expect_eventually(page, "window.__shiny.length === 2")
  click_fold(page, "dm")
  expect_eventually(page, "__t.rows('dm').length === 4")
  expect_identical(js(page, "window.__shiny"), list(NULL, list(table = "dm", column = "sex")))
})

test_that("the static SVG shows the same folds", {
  page <- local_widget_page(
    folding_widget(),
    before_load = "Object.defineProperty(window, 'ReactFlowBundle', {
      get: function() { return undefined; },
      set: function() {}
    });",
    ready = FALSE
  )
  wait_for(page, "document.querySelector('.lineage_flow svg') !== null")
  texts <- unlist(js(page, "__t.all('.lineage_flow svg text').map(function(t) { return t.textContent; })"))
  expect_setequal(texts, c(
    "dm", "3 unchanged", "id", "arm", "age",
    "ex", "id", "dose",
    "output", "4 unchanged", "trt", "older", "dose", "n_doses"
  ))
  expect_identical(
    unlist(js(page, "__t.all('.lineage_flow svg title').map(function(t) { return t.textContent; })")),
    c("sex, race, site", "id, sex, race, site")
  )
  expect_true(js(page, sprintf(
    "document.body.innerText.includes('Edges: %d')", length(page$x$edges)
  )))
})
