# Browser-level tests for the widget: real layout in headless Chrome, driven
# over the DevTools protocol with chromote. They sit outside tests/testthat
# and are .Rbuildignore'd, so they can never run in R CMD check or on CRAN,
# and chromote stays out of DESCRIPTION. Run them from the package root:
#
#   pkgload::load_all(); testthat::test_dir("tests/browser", package = "dplyneage")
#
# Environment variables, all optional:
#   DPLYNEAGE_BROWSER_BUNDLE_DIR  a source-mapped bundle to swap into each page
#                                 (srcjs/webpack.coverage.config.js builds one)
#   DPLYNEAGE_BROWSER_COVERAGE    directory for V8 coverage, one JSON per page
#   DPLYNEAGE_BROWSER_SHOTS       directory for a screenshot of each page

skip_if_no_browser <- function() {
  testthat::skip_if_not_installed("chromote")
  chrome <- tryCatch(suppressMessages(chromote::find_chrome()), error = function(e) NULL)
  testthat::skip_if(is.null(chrome), "Chrome is not available")
}

env_dir <- function(name) {
  path <- Sys.getenv(name)
  if (!nzchar(path)) {
    return(NULL)
  }
  # testthat runs from tests/browser, so anchor relative paths at the
  # package root, where the person typing them was standing
  if (!grepl("^(/|~|[A-Za-z]:)", path)) {
    path <- file.path(pkgload::pkg_path(), path)
  }
  dir.create(path, showWarnings = FALSE, recursive = TRUE)
  normalizePath(path)
}

q <- function(x) jsonlite::toJSON(x, auto_unbox = TRUE)

# Small in-page toolkit. Handles are matched by attribute comparison, as the
# widget does, because column names can hold characters a CSS selector would
# need escaped.
js_toolkit <- "
window.__t = {
  all: function(selector) { return Array.prototype.slice.call(document.querySelectorAll(selector)); },
  handle: function(nodeId, handleId, type) {
    return this.all('.react-flow__handle').find(function(h) {
      return h.dataset.nodeid === nodeId && h.dataset.handleid === handleId && h.classList.contains(type);
    });
  },
  row: function(nodeId, handleId) { return this.handle(nodeId, handleId, 'source').parentElement; },
  node: function(nodeId) {
    return this.all('.react-flow__node').find(function(n) { return n.dataset.id === nodeId; });
  },
  card: function(nodeId) { return this.node(nodeId).firstElementChild; },
  // The text of each row under a table's header, top to bottom
  rows: function(nodeId) {
    return Array.prototype.map.call(this.card(nodeId).lastElementChild.children, function(r) { return r.innerText; });
  },
  foldRow: function(nodeId) { return this.node(nodeId).querySelector('[aria-expanded]'); },
  // Position on the canvas, before the viewport's own pan and zoom
  position: function(nodeId) {
    var m = new DOMMatrixReadOnly(getComputedStyle(this.node(nodeId)).transform);
    return { x: m.e, y: m.f };
  },
  edge: function(edgeId) {
    return this.all('.react-flow__edge').find(function(g) { return g.dataset.id === edgeId; });
  },
  path: function(edgeId) { return this.edge(edgeId).querySelector('.react-flow__edge-path'); },
  center: function(el) {
    var r = el.getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  },
  // A point on the edge in screen space; t runs from 0 (source) to 1 (target)
  pointOn: function(edgeId, t) {
    var p = this.path(edgeId);
    var pt = p.getPointAtLength(p.getTotalLength() * t).matrixTransform(p.getScreenCTM());
    return { x: pt.x, y: pt.y };
  },
  // Each line on the canvas: the levels it leaves and arrives at, and where
  // the upright part between them stands
  lines: function() {
    return this.all('.react-flow__edge').map(function(g) {
      var p = g.querySelector('.react-flow__edge-path');
      var a = p.getPointAtLength(0);
      var b = p.getPointAtLength(p.getTotalLength());
      var low = 0, high = p.getTotalLength(), middle = high / 2;
      for (var i = 0; i < 30 && a.y !== b.y; i++) {
        middle = (low + high) / 2;
        if ((p.getPointAtLength(middle).y - a.y) / (b.y - a.y) < 0.5) low = middle; else high = middle;
      }
      return { id: g.dataset.id, left: a.x, from: a.y, turn: p.getPointAtLength(middle).x, to: b.y, right: b.x };
    });
  },
  zoom: function() {
    return new DOMMatrixReadOnly(getComputedStyle(document.querySelector('.react-flow__viewport')).transform).a;
  },
  legend: function() {
    var panel = document.querySelector('.react-flow__panel.top.right');
    return panel ? panel.innerText.split('\\n') : null;
  },
  // The column and edge hover cards share one floating div
  hoverCard: function() {
    var card = this.all('.react-flow div').find(function(d) { return d.style.zIndex === '1100'; });
    return card ? card.innerText : null;
  },
  button: function(title) {
    return this.all('.react-flow__controls button').find(function(b) { return b.title === title; });
  },
  widget: function() { return HTMLWidgets.find('.lineage_flow'); }
};
"

# Renders `widget` to a page, opens it in a fresh Chrome tab, and returns a
# handle for the helpers below. Everything is torn down with the calling test.
#   wrap         function(widget) returning tags, to place the widget inside
#                a scaled or hidden ancestor
#   before_load  JavaScript to run before any page script
#   setup        function(b) for DevTools calls that must precede navigation
#   ready        FALSE skips the wait for a mounted graph
#   folded       the columns that should open folded, as a named list by table
local_widget_page <- function(widget, wrap = identity, before_load = NULL,
                              setup = NULL, ready = TRUE, folded = list(),
                              env = parent.frame()) {
  skip_if_no_browser()

  dir <- withr::local_tempdir(.local_envir = env)
  file <- file.path(dir, "index.html")
  htmltools::save_html(htmltools::tagList(wrap(widget)), file = file, libdir = "lib")

  find_copy <- function(name) {
    normalizePath(list.files(dir, pattern = paste0("^", name, "$"), recursive = TRUE, full.names = TRUE))
  }
  built_bundle <- NULL
  bundle_dir <- env_dir("DPLYNEAGE_BROWSER_BUNDLE_DIR")
  if (!is.null(bundle_dir)) {
    built_bundle <- file.path(bundle_dir, "reactflow-bundle.min.js")
    stopifnot(file.copy(built_bundle, find_copy("reactflow-bundle[.]min[.]js"), overwrite = TRUE))
  }

  b <- chromote::ChromoteSession$new(width = 1400, height = 1000)
  b$Emulation$setDeviceMetricsOverride(
    width = 1400, height = 1000, deviceScaleFactor = 1, mobile = FALSE
  )
  # Uncaught exceptions and console.error calls, which is where the widget
  # reports a failed React render before falling back to the static SVG
  problems <- new.env()
  problems$seen <- character()
  b$Runtime$enable()
  b$Runtime$exceptionThrown(callback = function(msg) {
    detail <- msg$exceptionDetails
    text <- if (is.null(detail$exception$description)) detail$text else detail$exception$description
    problems$seen <- c(problems$seen, text)
  })
  b$Runtime$consoleAPICalled(callback = function(msg) {
    if (identical(msg$type, "error")) {
      args <- vapply(msg$args, function(a) as.character(c(a$value, a$description, "")[1]), "")
      problems$seen <- c(problems$seen, paste(args, collapse = " "))
    }
  })
  page <- list(b = b, dir = dir, x = widget$x, folded = folded, problems = problems)

  cov_dir <- env_dir("DPLYNEAGE_BROWSER_COVERAGE")
  if (!is.null(cov_dir)) {
    b$Profiler$enable()
    b$Profiler$startPreciseCoverage(callCount = TRUE, detailed = TRUE)
  }

  withr::defer({
    shots <- env_dir("DPLYNEAGE_BROWSER_SHOTS")
    if (!is.null(shots)) {
      try(b$screenshot(tempfile("page-", shots, ".png"), show = FALSE), silent = TRUE)
    }
    if (!is.null(cov_dir)) {
      write_coverage(b, cov_dir, find_copy("lineage_flow[.]js"), built_bundle)
    }
    try(b$close(), silent = TRUE)
  }, envir = env)

  if (!is.null(before_load)) {
    # Without Page.enable the script is accepted but never runs
    b$Page$enable()
    b$Page$addScriptToEvaluateOnNewDocument(source = before_load)
  }
  if (!is.null(setup)) {
    setup(b)
  }
  b$Page$navigate(paste0("file://", normalizePath(file)))
  wait_for(page, "document.readyState === 'complete' && typeof HTMLWidgets !== 'undefined'")
  js(page, js_toolkit)
  if (ready) {
    wait_for_flow(page)
  }
  page
}

# The converter reads scripts from disk after the pages are gone, so every
# url becomes a lasting path. The page holds verbatim copies: the widget
# script maps back to its source in inst/, the bundle to the built file,
# which has its source map beside it.
write_coverage <- function(b, cov_dir, widget_copy, built_bundle) {
  widget_src <- normalizePath(file.path(pkgload::pkg_path(), "inst", "htmlwidgets", "lineage_flow.js"))
  stopifnot(identical(unname(tools::md5sum(widget_copy)), unname(tools::md5sum(widget_src))))

  scripts <- list()
  for (script in b$Profiler$takePreciseCoverage()$result) {
    if (endsWith(script$url, "/lineage_flow.js")) {
      script$url <- widget_src
    } else if (!is.null(built_bundle) && endsWith(script$url, "/reactflow-bundle.min.js")) {
      script$url <- built_bundle
    } else {
      next
    }
    scripts[[length(scripts) + 1]] <- script
  }
  jsonlite::write_json(
    list(result = scripts),
    tempfile("session-", cov_dir, ".json"),
    auto_unbox = TRUE, digits = NA
  )
}

js <- function(page, expr) {
  res <- page$b$Runtime$evaluate(expr, returnByValue = TRUE, awaitPromise = TRUE)
  if (!is.null(res$exceptionDetails)) {
    detail <- res$exceptionDetails$exception$description
    stop("JavaScript error in `", expr, "`: ", if (is.null(detail)) res$exceptionDetails$text else detail, call. = FALSE)
  }
  res$result$value
}

# Polls instead of sleeping: fast when the page is fast, patient when CI is slow
wait_for <- function(page, expr, timeout = 15) {
  deadline <- Sys.time() + timeout
  repeat {
    if (isTRUE(js(page, expr))) {
      return(invisible(TRUE))
    }
    if (Sys.time() > deadline) {
      stop("Timed out after ", timeout, "s waiting for: ", expr, call. = FALSE)
    }
    Sys.sleep(0.05)
  }
}

# Waits until `expr` returns the same value on five consecutive polls
wait_stable <- function(page, expr, timeout = 15) {
  deadline <- Sys.time() + timeout
  last <- NULL
  same <- 0
  repeat {
    value <- js(page, expr)
    same <- if (identical(value, last)) same + 1 else 0
    last <- value
    if (same >= 5) {
      return(value)
    }
    if (Sys.time() > deadline) {
      stop("Timed out after ", timeout, "s waiting for a stable: ", expr, call. = FALSE)
    }
    Sys.sleep(0.05)
  }
}

table_handle <- "\ttable"
fold_handle <- "\tunchanged"

# The edges a payload should be drawn with. An indirect source is drawn once
# per target table, into its header, and edges between two fold rows share a
# line. `folded` names the columns folded away in each table.
drawn_edges <- function(x, folded = list()) {
  edges <- lapply(x$edges, function(e) {
    if (isTRUE(e$data$transformation %in% c("filter", "join", "group_by", "sort"))) {
      e$targetHandle <- table_handle
    } else if (e$targetHandle %in% folded[[e$target]]) {
      e$targetHandle <- fold_handle
    }
    if (e$sourceHandle %in% folded[[e$source]]) {
      e$sourceHandle <- fold_handle
    }
    e
  })
  ends <- lapply(edges, function(e) e[c("source", "sourceHandle", "target", "targetHandle")])
  edges[!duplicated(ends)]
}

# Mounted, measured, and done with its initial fitView
wait_for_flow <- function(page, n_nodes = length(page$x$nodes),
                          n_edges = length(drawn_edges(page$x, page$folded))) {
  wait_for(page, sprintf(
    "__t.all('.react-flow__node').length === %d &&
     __t.all('.react-flow__edge-path').length === %d &&
     __t.all('.react-flow__node').every(function(n) { return n.getBoundingClientRect().width > 0; })",
    n_nodes, n_edges
  ))
  wait_stable(page, "document.querySelector('.react-flow__viewport').style.transform")
  invisible(page)
}

# Real pointer and key events through Chrome's input pipeline, so hit testing
# and React's synthetic events behave as they do for a person
mouse_move <- function(page, point) {
  page$b$Input$dispatchMouseEvent(type = "mouseMoved", x = point$x, y = point$y)
  invisible(page)
}

mouse_click <- function(page, point) {
  mouse_move(page, point)
  for (type in c("mousePressed", "mouseReleased")) {
    page$b$Input$dispatchMouseEvent(
      type = type, x = point$x, y = point$y, button = "left", clickCount = 1
    )
  }
  invisible(page)
}

# React re-renders after the event, so state is awaited, not read once
expect_eventually <- function(page, expr, timeout = 5) {
  ok <- tryCatch(wait_for(page, expr, timeout = timeout), error = function(e) FALSE)
  testthat::expect_true(ok, label = paste("eventually:", expr))
}

mouse_drag <- function(page, from, to, steps = 6) {
  mouse_move(page, from)
  page$b$Input$dispatchMouseEvent(
    type = "mousePressed", x = from$x, y = from$y, button = "left", buttons = 1, clickCount = 1
  )
  for (i in seq_len(steps)) {
    page$b$Input$dispatchMouseEvent(
      type = "mouseMoved", button = "left", buttons = 1,
      x = from$x + (to$x - from$x) * i / steps,
      y = from$y + (to$y - from$y) * i / steps
    )
  }
  page$b$Input$dispatchMouseEvent(
    type = "mouseReleased", x = to$x, y = to$y, button = "left", clickCount = 1
  )
  invisible(page)
}

press_key <- function(page, key) {
  known <- list(
    Escape = list(code = "Escape", windowsVirtualKeyCode = 27),
    Enter = list(code = "Enter", windowsVirtualKeyCode = 13),
    ArrowUp = list(code = "ArrowUp", windowsVirtualKeyCode = 38),
    ArrowDown = list(code = "ArrowDown", windowsVirtualKeyCode = 40),
    " " = list(code = "Space", windowsVirtualKeyCode = 32)
  )
  for (type in c("keyDown", "keyUp")) {
    do.call(page$b$Input$dispatchKeyEvent, c(list(type = type, key = key), known[[key]]))
  }
  invisible(page)
}

press_escape <- function(page) press_key(page, "Escape")

# An empty spot, for taking the pointer off the graph
pane_corner <- function(page) {
  js(page, "(function() {
    var r = document.querySelector('.react-flow__pane').getBoundingClientRect();
    return { x: r.left + 15, y: r.top + 15 };
  })()")
}

click_column <- function(page, node, column) {
  mouse_click(page, js(page, sprintf("__t.center(__t.row(%s, %s))", q(node), q(column))))
}

hover_column <- function(page, node, column) {
  mouse_move(page, js(page, sprintf("__t.center(__t.row(%s, %s))", q(node), q(column))))
}

edge_id <- function(x, source, source_handle, target_handle = NULL) {
  hits <- Filter(function(e) {
    e$source == source && e$sourceHandle == source_handle &&
      (is.null(target_handle) || e$targetHandle == target_handle)
  }, x$edges)
  vapply(hits, function(e) e$id, "")
}

amber <- "rgb(245, 158, 11)"
selected_row <- "rgb(254, 243, 199)"

# The dashes an edge is drawn with, or "none" for a solid line
edge_dashes <- function(page, edge_id) {
  js(page, sprintf("getComputedStyle(__t.path(%s)).strokeDasharray", q(edge_id)))
}

# Screen-space distance, in px, between each end of every edge and the handle
# it should touch. Edges leave the right edge of the source handle and arrive
# at the left edge of the target handle, both at mid height.
edge_offsets <- function(page, folded) {
  edges <- lapply(drawn_edges(page$x, folded), function(e) {
    e[c("id", "source", "sourceHandle", "target", "targetHandle")]
  })
  js(page, sprintf("(function(edges) { return edges.map(function(e) {
    var s = __t.handle(e.source, e.sourceHandle, 'source').getBoundingClientRect();
    var t = __t.handle(e.target, e.targetHandle, 'target').getBoundingClientRect();
    var a = __t.pointOn(e.id, 0);
    var b = __t.pointOn(e.id, 1);
    return {
      id: e.id,
      source: Math.hypot(a.x - s.right, a.y - (s.top + s.height / 2)),
      target: Math.hypot(b.x - t.left, b.y - (t.top + t.height / 2))
    };
  }); })(%s)", q(edges)))
}

# Measured offsets are 0.000px with a correct bundle. Without the
# @xyflow/system patch they run from 50px to over 300px under an ancestor
# scale, so 1px separates the two cleanly.
expect_edges_on_handles <- function(page, folded = page$folded) {
  offsets <- edge_offsets(page, folded)
  testthat::expect_length(offsets, length(drawn_edges(page$x, folded)))
  for (offset in offsets) {
    testthat::expect_lt(offset$source, 1, label = paste("source end of", offset$id, "(px off its handle)"))
    testthat::expect_lt(offset$target, 1, label = paste("target end of", offset$id, "(px off its handle)"))
  }
}

# Every line drawn, with the columns it joins
drawn_lines <- function(page, folded = page$folded) {
  edges <- drawn_edges(page$x, folded)
  names(edges) <- vapply(edges, function(e) e$id, "")
  lapply(js(page, "__t.lines()"), function(line) c(line, edges[[line$id]]))
}

# Two lines read as one when they run level over the same stretch, or stand
# upright on top of each other. That is only right where they share an end
expect_lines_apart <- function(page, folded = page$folded) {
  lines <- drawn_lines(page, folded)
  end <- function(line, side) paste(line[[side]], line[[paste0(side, "Handle")]])
  joined <- vapply(lines, function(line) paste(end(line, "source"), end(line, "target")), "")
  misread <- character()
  for (a in lines) for (b in lines) {
    if (end(a, "source") == end(b, "source") || end(a, "target") == end(b, "target")) next
    level <- abs(a$from - b$to) < 8 && min(a$turn, b$right) - max(a$left, b$turn) > 4
    if (level && !paste(end(a, "source"), end(b, "target")) %in% joined) {
      misread <- c(misread, paste(end(a, "source"), "runs into", end(b, "target")))
    }
    shared <- min(max(a$from, a$to), max(b$from, b$to)) - max(min(a$from, a$to), min(b$from, b$to))
    if (a$id < b$id && shared > 4 && abs(a$turn - b$turn) < 2) {
      misread <- c(misread, paste(a$id, "lies on", b$id))
    }
  }
  testthat::expect_gt(length(lines), 1)
  testthat::expect_identical(misread, character())
}

# The target columns of a table, in the order their lines turn, left to right
turn_order <- function(page, target, folded = page$folded) {
  lines <- Filter(function(line) line$target == target, drawn_lines(page, folded))
  turns <- vapply(lines, function(line) line$turn, 1)
  unique(vapply(lines[order(turns)], function(line) line$targetHandle, ""))
}

# Fixtures ---------------------------------------------------------------

# A filter, a computed column, and a labelled source column: direct and
# indirect edges, an edge label, an expression, and hover metadata, all from
# the pure-R engine
rich_widget <- function(...) {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  df <- data.frame(id = 1L, amount = 2.5, region = "x")
  attr(df$amount, "label") <- "Order amount"
  lineage <- dbplyr::tbl_lazy(df, name = "orders") |>
    dplyr::filter(region == "x") |>
    dplyr::mutate(doubled = amount * 2) |>
    dplyr::select(id, doubled) |>
    extract_lineage(engine = "r", include_indirect = TRUE)
  lineage_flow(lineage, ...)
}

# One group key passed through and one sum, from the pure-R engine
aggregation_widget <- function(...) {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  lineage <- dbplyr::tbl_lazy(data.frame(customer_id = 1L, amount = 2.5), name = "orders") |>
    dplyr::group_by(customer_id) |>
    dplyr::summarise(total = sum(amount, na.rm = TRUE)) |>
    extract_lineage(engine = "r")
  lineage_flow(lineage, ...)
}

# Two more columns than its source, so by itself the layout puts each row of
# the output level with the row above it in the source, from the pure-R engine
growing_widget <- function(...) {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  lineage <- dbplyr::tbl_lazy(data.frame(id = 1L, qty = 1L, price = 2, cost = 1), name = "orders") |>
    dplyr::mutate(revenue = qty * price, margin = price - cost) |>
    extract_lineage(engine = "r")
  lineage_flow(lineage, ...)
}

# `report` reads `daily` and also `orders`, two layers to its left, from the
# pure-R engine
skipping_widget <- function(...) {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  orders <- dbplyr::tbl_lazy(data.frame(id = 1L, day = 1L, amount = 2, region = "x"), name = "orders")
  daily <- orders |>
    dplyr::group_by(day) |>
    dplyr::summarise(total = sum(amount, na.rm = TRUE), n_orders = dplyr::n())
  report <- orders |>
    dplyr::left_join(dbplyr::tbl_lazy(data.frame(day = 1L, total = 1, n_orders = 1L), name = "daily"), by = "day") |>
    dplyr::mutate(share = amount / total) |>
    dplyr::select(id, region, day, n_orders, share)
  lineage_flow(extract_lineage(list(daily = daily, report = report), engine = "r"), ...)
}

# Three output columns shaped by a filter column and a column that both
# filters and sorts, from the pure-R engine
indirect_widget <- function(...) {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  lineage <- dbplyr::tbl_lazy(
    data.frame(id = 1L, amount = 2.5, region = "x", day = 1L),
    name = "orders"
  ) |>
    dplyr::filter(region == "x", day > 0L) |>
    dplyr::arrange(day) |>
    dplyr::mutate(doubled = amount * 2) |>
    dplyr::select(id, amount, doubled) |>
    extract_lineage(engine = "r", include_indirect = TRUE)
  lineage_flow(lineage, ...)
}

# A long table over a short one, joined: passthroughs, a rename, a computed
# column, an aggregation, and an n() column with no source, from the pure-R
# engine. `folds` is what should open folded.
folding_widget <- function(..., fold_over = 5) {
  testthat::skip_if_not_installed("dplyr")
  testthat::skip_if_not_installed("dbplyr", "2.5.0")

  lazy <- function(name, columns) {
    df <- as.data.frame(stats::setNames(as.list(seq_along(columns)), columns))
    dbplyr::tbl_lazy(df, name = name)
  }
  doses <- lazy("ex", c("id", "dose")) |>
    dplyr::group_by(id) |>
    dplyr::summarise(dose = sum(dose, na.rm = TRUE), n_doses = dplyr::n())
  lineage <- lazy("dm", c("id", "sex", "race", "site", "arm", "age")) |>
    dplyr::left_join(doses, by = "id") |>
    dplyr::mutate(older = age + 1L) |>
    dplyr::select(id, sex, race, site, trt = arm, older, dose, n_doses) |>
    extract_lineage(engine = "r", include_indirect = TRUE)
  lineage_flow(lineage, ..., fold_over = fold_over)
}
folds <- list(
  dm = c("sex", "race", "site"),
  output = c("id", "sex", "race", "site")
)
