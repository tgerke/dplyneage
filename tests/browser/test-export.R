# Record the download instead of performing it, so nothing lands on disk
record_downloads <- "
  window.__downloads = [];
  HTMLAnchorElement.prototype.click = function() {
    window.__downloads.push({ download: this.download, href: this.href });
  };
"

exported_size <- function(page) {
  mouse_click(page, js(page, "__t.center(__t.button('Download PNG'))"))
  wait_for(page, "window.__downloads.length === 1")
  js(page, "new Promise(function(resolve, reject) {
    var img = new Image();
    img.onload = function() { resolve({ width: img.naturalWidth, height: img.naturalHeight }); };
    img.onerror = function() { reject(new Error('the exported PNG does not decode')); };
    img.src = window.__downloads[0].href;
  })")
}

test_that("the export button downloads a PNG of the graph", {
  page <- local_widget_page(lineage_example(), before_load = record_downloads)
  size <- exported_size(page)

  expect_identical(js(page, "window.__downloads[0].download"), "lineage.png")
  expect_true(js(page, "window.__downloads[0].href.startsWith('data:image/png;base64,')"))
  # 2x the node bounds plus padding, never above 4096px a side
  expect_gt(size$width, 1000)
  expect_lte(size$width, 4096)
  expect_gt(size$height, 500)
  expect_lte(size$height, 4096)
  expect_identical(page$problems$seen, character())
})

# The header and fold handles carry ids no column could have. The export
# serializes the DOM to XML, which rejects some characters outright.
test_that("a folded graph exports as it is drawn", {
  page <- local_widget_page(folding_widget(), folded = folds, before_load = record_downloads)
  folded <- exported_size(page)
  page <- local_widget_page(folding_widget(fold_over = Inf), before_load = record_downloads)
  full <- exported_size(page)

  expect_equal(folded$width, full$width)
  # dm loses two rows, at 2x
  expect_equal(full$height - folded$height, 2 * 2 * 33)
  expect_identical(page$problems$seen, character())
})
