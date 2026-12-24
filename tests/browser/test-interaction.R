# Checks for the cone's own 0.15: after a release by click or Escape the
# pointer still rests on the row, so hover dimming (0.3) rightly remains
expect_cone_released <- function(page) {
  expect_eventually(page, "__t.all('.react-flow__node').every(function(n) {
    return n.firstElementChild.style.opacity === '1';
  })")
  expect_eventually(page, "__t.all('.react-flow__edge-path').every(function(p) {
    return p.style.opacity !== '0.15';
  })")
}

test_that("clicking a column isolates its cone", {
  page <- local_widget_page(lineage_example())
  traced <- edge_id(page$x, "orders", "order_date")
  expect_length(traced, 1)

  click_column(page, "orders", "order_date")

  expect_eventually(page, sprintf(
    "getComputedStyle(__t.row('orders', 'order_date')).backgroundColor === %s", q(selected_row)
  ))
  # customers has no column in the cone, so the whole node dims
  expect_eventually(page, "__t.card('customers').style.opacity === '0.3'")
  expect_identical(js(page, "__t.card('orders').style.opacity"), "1")
  expect_identical(js(page, "__t.card('customer_summary').style.opacity"), "1")
  # rows outside the cone dim on the nodes that stay lit
  expect_identical(js(page, "__t.row('orders', 'order_id').style.opacity"), "0.35")
  expect_identical(js(page, "__t.row('customer_summary', 'email').style.opacity"), "0.35")
  expect_identical(js(page, "__t.row('customer_summary', 'first_order').style.opacity"), "1")

  for (edge in page$x$edges) {
    opacity <- js(page, sprintf("__t.path(%s).style.opacity", q(edge$id)))
    expect_identical(opacity, if (edge$id %in% traced) "" else "0.15", label = edge$id)
  }
})

# The opacity a label is drawn with, "" at full strength
label_opacity <- function(page, text) {
  js(page, sprintf("__t.all('.react-flow__edgelabel-renderer > div').find(function(div) {
    return div.innerText === %s;
  }).style.opacity", q(text)))
}

test_that("a trace dims the labels of the lines it dims", {
  page <- local_widget_page(lineage_example())

  click_column(page, "orders", "order_date")
  expect_eventually(page, "__t.card('customers').style.opacity === '0.3'")
  expect_identical(label_opacity(page, "MIN()"), "")
  expect_identical(label_opacity(page, "SUM()"), "0.35")

  press_escape(page)
  expect_cone_released(page)
  expect_identical(label_opacity(page, "SUM()"), "")
})

test_that("a label stays lit while any line into its column does", {
  # R puts the label of `margin` on the line from price, not the one from cost
  page <- local_widget_page(growing_widget())
  dimmed <- function(id) sprintf("__t.path(%s).style.opacity === '0.15'", q(id))
  from_price <- Filter(function(e) identical(e$label, "price - cost"), page$x$edges)
  expect_identical(from_price[[1]]$sourceHandle, "price")

  click_column(page, "orders", "cost")
  expect_eventually(page, dimmed(from_price[[1]]$id))
  expect_identical(label_opacity(page, "price - cost"), "")
  expect_identical(label_opacity(page, "qty * price"), "0.35")
})

test_that("a label dims with its line when a trace reaches the column another way", {
  # The filter on region reaches `doubled`, but not through amount * 2
  page <- local_widget_page(rich_widget())

  click_column(page, "orders", "region")
  expect_eventually(page, sprintf("__t.path(%s).style.opacity === '0.15'", q(edge_id(page$x, "orders", "amount")[[1]])))
  expect_identical(js(page, "__t.row('output', 'doubled').style.opacity"), "1")
  expect_identical(label_opacity(page, "amount * 2"), "0.35")
})

test_that("a trace and a hover light the one edge drawn for an indirect source", {
  page <- local_widget_page(indirect_widget())
  drawn <- edge_id(page$x, "orders", "region")[[1]]
  other <- edge_id(page$x, "orders", "id")
  opacity <- function(id) js(page, sprintf("__t.path(%s).style.opacity", q(id)))

  # `doubled` is reached by a region edge that is merged into another's line
  hover_column(page, "output", "doubled")
  expect_eventually(page, sprintf("__t.path(%s).style.stroke === %s", q(drawn), q(amber)))
  expect_identical(opacity(other), "0.3")

  click_column(page, "output", "doubled")
  mouse_move(page, pane_corner(page))
  expect_eventually(page, sprintf("__t.path(%s).style.opacity === '0.15'", q(other)))
  expect_identical(opacity(drawn), "")
  press_escape(page)

  # An indirect source reaches every column of the table it shapes
  click_column(page, "orders", "region")
  mouse_move(page, pane_corner(page))
  expect_eventually(page, sprintf("__t.path(%s).style.opacity === '0.15'", q(other)))
  expect_identical(opacity(drawn), "")
  for (column in c("id", "amount", "doubled")) {
    expect_identical(js(page, sprintf("__t.row('output', %s).style.opacity", q(column))), "1")
  }
})

test_that("a second click, Escape, and a pane click each release the cone", {
  page <- local_widget_page(lineage_example())
  dimmed <- "__t.card('customers').style.opacity === '0.3'"

  click_column(page, "orders", "order_date")
  expect_eventually(page, dimmed)
  click_column(page, "orders", "order_date")
  expect_cone_released(page)

  click_column(page, "orders", "order_date")
  expect_eventually(page, dimmed)
  press_escape(page)
  expect_cone_released(page)

  click_column(page, "orders", "order_date")
  expect_eventually(page, dimmed)
  mouse_click(page, pane_corner(page))
  expect_cone_released(page)
})

test_that("hovering a column highlights its edges and dims the rest", {
  page <- local_widget_page(rich_widget())
  lit <- edge_id(page$x, "orders", "amount")
  other <- edge_id(page$x, "orders", "id")

  hover_column(page, "orders", "amount")

  expect_eventually(page, sprintf("__t.path(%s).style.stroke === %s", q(lit), q(amber)))
  expect_identical(js(page, sprintf("__t.path(%s).style.strokeWidth", q(lit))), "3")
  expect_identical(js(page, sprintf("__t.path(%s).style.opacity", q(other))), "0.3")

  mouse_move(page, pane_corner(page))
  expect_eventually(page, sprintf("__t.path(%s).style.strokeWidth === '2'", q(lit)))
  expect_identical(js(page, sprintf("__t.path(%s).style.opacity", q(other))), "")
})

test_that("hovering keeps direct edges solid and indirect edges dashed", {
  page <- local_widget_page(rich_widget())
  direct <- edge_id(page$x, "orders", "amount")
  indirect <- edge_id(page$x, "orders", "region", "id")

  hover_column(page, "orders", "amount")
  expect_eventually(page, sprintf("__t.path(%s).style.stroke === %s", q(direct), q(amber)))
  expect_identical(edge_dashes(page, direct), "none")

  hover_column(page, "orders", "region")
  expect_eventually(page, sprintf("__t.path(%s).style.stroke === %s", q(indirect), q(amber)))
  expect_identical(edge_dashes(page, indirect), "6px, 4px")
})

test_that("the column card shows type and label, and only where metadata exists", {
  widget <- rich_widget()
  orders <- which(vapply(widget$x$nodes, function(n) n$id, "") == "orders")
  widget$x$nodes[[orders]]$data$columnTypes <- list(amount = "DOUBLE")
  page <- local_widget_page(widget)

  hover_column(page, "orders", "amount")
  expect_eventually(page, "__t.hoverCard() !== null")
  expect_identical(
    strsplit(js(page, "__t.hoverCard()"), "\n")[[1]],
    c("amount", "DOUBLE", "Order amount")
  )

  # id carries no type or label: its edge lights up but no card appears
  hover_column(page, "orders", "id")
  expect_eventually(page, sprintf(
    "__t.path(%s).style.stroke === %s", q(edge_id(page$x, "orders", "id")), q(amber)
  ))
  expect_null(js(page, "__t.hoverCard()"))
})

test_that("the edge card names the kinds and what they apply to", {
  page <- local_widget_page(indirect_widget())
  direct <- edge_id(page$x, "orders", "amount", "doubled")
  indirect <- edge_id(page$x, "orders", "day", "id")

  # Close to the source, where no other edge shares the line
  mouse_move(page, js(page, sprintf("__t.pointOn(%s, 0.05)", q(direct))))
  expect_eventually(page, "__t.hoverCard() !== null")
  expect_identical(
    tolower(strsplit(js(page, "__t.hoverCard()"), "\n")[[1]]),
    c("transformation", "amount * 2")
  )

  mouse_move(page, pane_corner(page))
  expect_eventually(page, "__t.hoverCard() === null")

  mouse_move(page, js(page, sprintf("__t.pointOn(%s, 0.05)", q(indirect))))
  expect_eventually(page, "__t.hoverCard() !== null")
  expect_identical(
    tolower(strsplit(js(page, "__t.hoverCard()"), "\n")[[1]]),
    c("filter, sort", "applies to the whole table")
  )
})

test_that("the traced column is reported to Shiny as <id>_selected", {
  page <- local_widget_page(
    lineage_example(),
    before_load = "
      window.__shiny = [];
      window.Shiny = { setInputValue: function(name, value) { window.__shiny.push([name, value]); } };
    "
  )
  input <- paste0(js(page, "document.querySelector('.lineage_flow').id"), "_selected")
  last <- "window.__shiny[window.__shiny.length - 1]"

  # published as null on mount so the input always exists
  expect_identical(js(page, last), list(input, NULL))

  click_column(page, "orders", "order_date")
  expect_eventually(page, paste0(last, "[1] !== null"))
  expect_identical(js(page, last), list(input, list(table = "orders", column = "order_date")))

  press_escape(page)
  expect_eventually(page, paste0(last, "[1] === null"))
  expect_identical(page$problems$seen, character())
})

test_that("dragging a table past its source nests its lines the other way round", {
  page <- local_widget_page(growing_widget())
  # The passthrough columns run up at first, so the top row turns first
  straight <- function(order) order[order %in% c("id", "qty", "price", "cost")]
  expect_identical(straight(turn_order(page, "output")), c("id", "qty", "price", "cost"))

  grip <- js(page, "(function() {
    var header = __t.card('output').firstElementChild.getBoundingClientRect();
    return { x: header.left + header.width / 2, y: header.top + header.height / 2 };
  })()")
  mouse_drag(page, grip, list(x = grip$x, y = grip$y + 250))

  expect_eventually(page, "__t.position('output').y > __t.position('orders').y + 50")
  Sys.sleep(0.3)
  expect_identical(straight(turn_order(page, "output")), c("cost", "price", "qty", "id"))
  expect_edges_on_handles(page)
})
