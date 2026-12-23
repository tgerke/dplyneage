open_search <- function(page) {
  mouse_click(page, js(page, "__t.center(__t.button('Find a column'))"))
  wait_for(page, "document.activeElement.tagName === 'INPUT'")
}

# Type into the box, over whatever it holds
search_for <- function(page, text) {
  js(page, "document.activeElement.select(); true")
  page$b$Input$insertText(text = text)
  invisible(page)
}

options_found <- "__t.all('[role=\"option\"]')"

results <- function(page) {
  unlist(js(page, paste0(options_found, ".map(function(o) {
    return Array.prototype.map.call(o.children, function(c) { return c.textContent; }).join(' in ');
  })")))
}

match_count <- "document.querySelector('[aria-live]').textContent"

is_traced <- function(node, column) {
  sprintf("getComputedStyle(__t.row(%s, %s)).backgroundColor === %s", q(node), q(column), q(selected_row))
}

zoom <- "new DOMMatrixReadOnly(getComputedStyle(document.querySelector('.react-flow__viewport')).transform).a"

# How far, in px, an element sits from the middle of the canvas
off_center <- function(page, element) {
  js(page, sprintf("(function() {
    var pane = __t.center(document.querySelector('.react-flow'));
    var at = __t.center(%s);
    return Math.max(Math.abs(at.x - pane.x), Math.abs(at.y - pane.y));
  })()", element))
}

# Ten tables in a row, which open far too small to read
pipeline_widget <- function() {
  ids <- paste0("step", 1:10)
  lineage_flow(
    lapply(1:10, function(i) {
      create_table_node(ids[[i]], c("id", paste0("value", i)), x = 400 * i, y = 0)
    }),
    lapply(1:9, function(i) create_column_edge(ids[[i]], "id", ids[[i + 1]], "id"))
  )
}

test_that("the magnifier opens a box that lists matching columns", {
  page <- local_widget_page(lineage_example())
  expect_null(js(page, "document.querySelector('.react-flow input')"))

  open_search(page)
  expect_identical(js(page, match_count), "")

  search_for(page, "customer_id")
  expect_eventually(page, paste(options_found, ".length === 3"))
  expect_identical(
    results(page),
    c("customer_id in customers", "customer_id in orders", "customer_id in customer_summary")
  )
  expect_identical(js(page, match_count), "3 matches")

  search_for(page, "orders.total")
  expect_eventually(page, paste(match_count, "=== '1 match'"))
  expect_identical(results(page), "total_amount in orders")

  search_for(page, "no such column")
  expect_eventually(page, paste(match_count, "=== 'No match'"))
  expect_null(results(page))

  mouse_click(page, js(page, "__t.center(__t.button('Find a column'))"))
  expect_eventually(page, "document.querySelector('.react-flow input') === null")
  expect_identical(page$problems$seen, character())
})

test_that("picking a match zooms to the column and traces it", {
  page <- local_widget_page(
    pipeline_widget(),
    before_load = "
      window.__shiny = [];
      window.Shiny = { setInputValue: function(name, value) { window.__shiny.push(value); } };
    "
  )
  expect_lt(js(page, zoom), 0.5)

  open_search(page)
  search_for(page, "value7")
  expect_eventually(page, paste(options_found, ".length === 1"))
  # The diagram behind the list must not show through its text
  expect_identical(
    js(page, "getComputedStyle(document.querySelector('[role=\"listbox\"]').parentElement).backgroundColor"),
    "rgb(255, 255, 255)"
  )
  mouse_click(page, js(page, paste0("__t.center(", options_found, "[0])")))
  expect_eventually(page, is_traced("step7", "value7"))
  wait_stable(page, zoom)

  expect_equal(js(page, zoom), 1)
  expect_lt(off_center(page, "__t.row('step7', 'value7')"), 2)
  expect_identical(js(page, "window.__shiny"), list(NULL, list(table = "step7", column = "value7")))

  # The box keeps the focus, ready for the next search
  search_for(page, "value2")
  expect_eventually(page, paste(options_found, ".length === 1"))
  press_key(page, "Enter")
  expect_eventually(page, is_traced("step2", "value2"))
  wait_stable(page, "__t.center(__t.row('step2', 'value2')).x")
  expect_lt(off_center(page, "__t.row('step2', 'value2')"), 2)
  expect_identical(page$problems$seen, character())
})

test_that("a closer zoom is kept", {
  page <- local_widget_page(lineage_example())
  for (i in 1:4) mouse_click(page, js(page, "__t.center(__t.button('Zoom In'))"))
  wait_stable(page, zoom)
  close <- js(page, zoom)
  expect_gt(close, 1)

  open_search(page)
  search_for(page, "signup_date")
  press_key(page, "Enter")
  expect_eventually(page, is_traced("customers", "signup_date"))
  wait_stable(page, "__t.center(__t.row('customers', 'signup_date')).x")
  expect_equal(js(page, zoom), close)
})

test_that("the list works from the keyboard, and Escape closes the box before the trace", {
  page <- local_widget_page(lineage_example())
  open_search(page)
  search_for(page, "customer_id")
  expect_eventually(page, paste(options_found, ".length === 3"))
  active <- paste0(options_found, ".findIndex(function(o) { return o.getAttribute('aria-selected') === 'true'; })")
  expect_equal(js(page, active), 0)

  press_key(page, "ArrowDown")
  expect_eventually(page, paste(active, "=== 1"))
  # Up from the first match wraps around to the last
  press_key(page, "ArrowUp")
  press_key(page, "ArrowUp")
  expect_eventually(page, paste(active, "=== 2"))
  press_key(page, "Enter")
  expect_eventually(page, is_traced("customer_summary", "customer_id"))

  press_escape(page)
  expect_eventually(page, "document.querySelector('.react-flow input') === null")
  expect_true(js(page, is_traced("customer_summary", "customer_id")))
  expect_true(js(page, "document.activeElement === __t.button('Find a column')"))

  press_escape(page)
  expect_eventually(page, paste0("!(", is_traced("customer_summary", "customer_id"), ")"))
})

test_that("a folded column is found at its fold row", {
  page <- local_widget_page(folding_widget(), folded = folds)
  open_search(page)
  search_for(page, "race")
  expect_eventually(page, paste(options_found, ".length === 2"))
  expect_identical(results(page), c("race in dm", "race in output"))

  press_key(page, "Enter")
  expect_eventually(page, "__t.foldRow('dm').innerText === 'race + 2 unchanged'")
  wait_stable(page, "__t.center(__t.foldRow('dm')).x")
  expect_identical(js(page, "__t.foldRow('dm').getAttribute('aria-expanded')"), "false")
  expect_identical(js(page, "getComputedStyle(__t.foldRow('dm')).backgroundColor"), selected_row)
  expect_lt(off_center(page, "__t.foldRow('dm')"), 2)
})

test_that("a long list of matches is cut off and scrolls", {
  page <- local_widget_page(
    lineage_flow(list(create_table_node("wide", paste0("col", 1:60))), list())
  )
  open_search(page)
  search_for(page, "col")
  expect_eventually(page, paste(match_count, "=== '60 matches'"))
  expect_equal(js(page, paste0(options_found, ".length")), 50)
  expect_true(js(page, "document.querySelector('.react-flow').innerText.includes('10 more')"))

  press_key(page, "ArrowUp")
  in_view <- paste0("(function() {
    var last = ", options_found, "[49];
    var list = last.parentElement.getBoundingClientRect();
    var row = last.getBoundingClientRect();
    return row.top >= list.top - 1 && row.bottom <= list.bottom + 1;
  })()")
  expect_eventually(page, in_view)
})

test_that("the box stays clear of the controls and the legend in a small widget", {
  page <- local_widget_page(
    lineage_example(),
    wrap = function(widget) {
      widget$width <- "375px"
      widget$height <- "200px"
      widget
    }
  )
  open_search(page)
  search_for(page, "o")
  expect_eventually(page, paste(options_found, ".length > 5"))
  boxes <- js(page, "[
    document.querySelector('.react-flow input').closest('.react-flow__panel'),
    document.querySelector('.react-flow__controls'),
    document.querySelector('.react-flow__panel.top.right')
  ].map(function(el) {
    var r = el.getBoundingClientRect();
    return { left: r.left, right: r.right, top: r.top, bottom: r.bottom };
  })")
  expect_gte(boxes[[1]]$left, boxes[[2]]$right)
  expect_lte(boxes[[1]]$right, boxes[[3]]$left)

  # The list gives way instead of running off the bottom
  expect_lte(boxes[[1]]$bottom, js(page, "document.querySelector('.react-flow').getBoundingClientRect().bottom"))
  expect_true(js(page, "(function() {
    var list = document.querySelector('[role=\"listbox\"]');
    return list.scrollHeight > list.clientHeight && list.clientHeight > 60;
  })()"))
})
