scaled <- function(factor) {
  function(widget) {
    htmltools::div(
      style = sprintf("transform: scale(%s); transform-origin: 0 0; width: 1400px;", factor),
      widget
    )
  }
}

test_that("edges meet their handles", {
  expect_edges_on_handles(local_widget_page(lineage_example()))
  expect_edges_on_handles(local_widget_page(indirect_widget()))
})

# Regression test for srcjs/patches/@xyflow+system+0.0.84.patch: a reveal.js
# slide or zoomed iframe scales the widget from outside, which React Flow's
# handle measurement does not account for on its own
test_that("edges meet their handles under an ancestor CSS scale", {
  expect_edges_on_handles(local_widget_page(lineage_example(), wrap = scaled(0.6)))
  expect_edges_on_handles(local_widget_page(rich_widget(), wrap = scaled(1.5)))
})

test_that("edges stay on their handles through zooming", {
  page <- local_widget_page(lineage_example())
  before <- js(page, "__t.zoom()")
  mouse_click(page, js(page, "__t.center(__t.button('Zoom Out'))"))
  wait_for(page, sprintf("__t.zoom() < %s", before))
  wait_stable(page, "document.querySelector('.react-flow__viewport').style.transform")
  expect_edges_on_handles(page)
})

test_that("a dragged node takes its edges with it", {
  page <- local_widget_page(lineage_example())
  header <- js(page, "__t.center(__t.card('orders').firstElementChild)")
  before <- js(page, "__t.node('orders').style.transform")

  mouse_drag(page, header, list(x = header$x - 120, y = header$y + 60))

  wait_for(page, sprintf("__t.node('orders').style.transform !== %s", q(before)))
  wait_stable(page, "__t.node('orders').style.transform")
  expect_edges_on_handles(page)
})
