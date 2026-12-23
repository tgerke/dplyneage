#' Render an interactive column lineage diagram
#'
#' Draws a lineage graph with [React Flow](https://reactflow.dev/): tables
#' as draggable nodes, column-to-column edges, and zoom/pan controls. Pass
#' the result of [extract_lineage()] directly (it is detected
#' automatically, so piping works), or build `nodes` and `edges` yourself
#' with [create_table_node()] and [create_column_edge()].
#'
#' Clicking a column isolates its trace cone (the transitive upstream and
#' downstream subgraph) and dims everything else; clicking it again,
#' clicking the background, or pressing Escape releases it. In Shiny, the
#' traced column is reported as `input$<outputId>_selected`, a list with
#' `table` and `column` entries (`NULL` when nothing is traced).
#'
#' Hovering a column shows a small card with its captured type and label
#' (see [extract_lineage()]'s `schema` and `labels` arguments); columns
#' with neither stay quiet. The static SVG fallback shows the same
#' information through native browser tooltips.
#'
#' A column that filters, joins, groups, or sorts a table shapes every
#' column in it (see [extract_lineage()]'s `include_indirect` argument),
#' so it is drawn once, as a dashed edge into the table's header. Only
#' the drawing combines those edges: [lineage_edges()] and the exports
#' list one per output column.
#'
#' A table with more than `fold_over` columns opens with its unchanged
#' columns folded into one row, such as "23 unchanged". Clicking the row
#' shows them in place, and clicking it again folds them. A column counts
#' as unchanged when every direct edge on it passes it along under the
#' same name. Renamed columns, computed columns and the columns they are
#' computed from, and columns with no source, such as `n()`, stay visible.
#' So do columns that filter, join, group, or sort a table, if the lineage
#' was extracted with `include_indirect = TRUE`. Edges made with
#' [create_column_edge()] do not record a transformation, so a diagram
#' built by hand never folds.
#'
#' The magnifier in the zoom controls opens a column search. It lists the
#' columns whose names contain the typed text, and picking one zooms to it
#' and traces it. To search within one table, start with its name and a
#' dot, as in `orders.amount`.
#'
#' @param nodes The output of [extract_lineage()], or a list of nodes
#'   created with [create_table_node()].
#' @param edges A list of edges created with [create_column_edge()].
#'   Ignored when `nodes` is an [extract_lineage()] result, which carries
#'   its own edges.
#' @param width,height CSS dimensions of the widget, e.g. `"100%"` or
#'   `"600px"`. Default to full width and 600px tall.
#' @param elementId Explicit HTML element id for the widget. Usually left
#'   `NULL` so one is generated.
#' @param minimap If `TRUE`, draws a pannable overview map in the corner.
#'   Off by default; it earns its space on large multi-model graphs.
#' @param legend If `TRUE` (the default), overlays a small legend naming
#'   the node colors and edge styles present in the graph.
#' @param theme `"light"` (the default), `"dark"`, or `"auto"`, which
#'   follows the viewer's `prefers-color-scheme`. That is the
#'   operating-system setting, not the theme of a surrounding Quarto or
#'   R Markdown document, so documents rendered dark should pass
#'   `theme = "dark"` explicitly.
#' @param export_button If `TRUE` (the default), the zoom controls gain a
#'   button that downloads the diagram as a PNG.
#' @param fold_over Fold the unchanged columns of tables with more than
#'   this many columns (see Details). `Inf` never folds.
#' @param search_button If `TRUE` (the default), the zoom controls gain a
#'   button that opens a column search.
#' @return An htmlwidget that prints in the RStudio viewer, R Markdown /
#'   Quarto documents, and Shiny apps.
#' @seealso [extract_lineage()] to compute lineage automatically;
#'   [lineage_flowOutput()] and [renderLineageFlow()] for Shiny.
#' @export
#' @examples
#' # Build a small diagram by hand
#' nodes <- list(
#'   create_table_node("orders", c("order_id", "amount"), x = 0, y = 0),
#'   create_table_node("daily_totals", c("total"),
#'     x = 400, y = 0, table_type = "target"
#'   )
#' )
#' edges <- list(
#'   create_column_edge("orders", "amount", "daily_totals", "total",
#'     label = "SUM()"
#'   )
#' )
#' lineage_flow(nodes, edges)
#'
#' # Dark theme with the overview map
#' lineage_flow(nodes, edges, theme = "dark", minimap = TRUE)
#' @examplesIf identical(Sys.getenv("NOT_CRAN"), "true") && dplyneage::has_sqlglot()
#' # Or pipe from extract_lineage()
#' extract_lineage("SELECT id, name FROM customers") |>
#'   lineage_flow()
lineage_flow <- function(nodes = list(), edges = list(), width = NULL, height = NULL,
                         elementId = NULL, minimap = FALSE, legend = TRUE,
                         theme = c("light", "dark", "auto"), export_button = TRUE,
                         fold_over = 15, search_button = TRUE) {
  theme <- match.arg(theme)
  if (!is.numeric(fold_over) || length(fold_over) != 1 || is.na(fold_over)) {
    stop("`fold_over` must be a single number, or Inf to never fold.", call. = FALSE)
  }

  # Detect if 'nodes' is actually the output from extract_lineage()
  # (a list with both $nodes and $edges components)
  if (is.list(nodes) && !is.null(nodes$nodes) && !is.null(nodes$edges)) {
    # Extract the nodes and edges from the lineage object
    lineage_obj <- nodes
    nodes <- lineage_obj$nodes
    edges <- lineage_obj$edges
  }

  # Set default dimensions if not specified (important for RStudio viewer)
  if (is.null(width)) {
    width <- "100%"
  }
  if (is.null(height)) {
    height <- "600px"
  }

  x <- list(
    nodes = nodes,
    edges = edges,
    options = list(
      minimap = isTRUE(minimap),
      legend = isTRUE(legend),
      theme = theme,
      exportButton = isTRUE(export_button),
      foldOver = fold_over,
      searchButton = isTRUE(search_button)
    )
  )
  
  widget <- htmlwidgets::createWidget(
    name = 'lineage_flow',
    x,
    width = width,
    height = height,
    package = 'dplyneage',
    elementId = elementId,
    sizingPolicy = htmlwidgets::sizingPolicy(
      defaultWidth = "100%",
      defaultHeight = "600px",
      viewer.defaultWidth = "100%",
      viewer.defaultHeight = "600px",
      browser.defaultWidth = "100%",
      browser.defaultHeight = "600px",
      knitr.defaultWidth = "100%",
      knitr.defaultHeight = "600px",
      padding = 0,
      viewer.padding = 0,
      browser.padding = 0,
      knitr.figure = FALSE,
      fill = TRUE
    )
  )
  
  widget
}

#' Shiny bindings for lineage_flow
#'
#' Output and render functions for using lineage_flow within Shiny
#' applications and interactive Rmd documents. When the viewer clicks a
#' column to trace it, the app receives `input$<outputId>_selected`: a
#' list with `table` and `column` entries, or `NULL` once the trace is
#' released, ready to feed [lineage_upstream()] and
#' [lineage_downstream()] on the server side.
#'
#' @param outputId output variable to read from
#' @param width,height Must be a valid CSS unit (like \code{'100\%'},
#'   \code{'400px'}, \code{'auto'}) or a number, which will be coerced to a
#'   string and have \code{'px'} appended.
#' @param expr An expression that generates a lineage_flow
#' @param env The environment in which to evaluate \code{expr}.
#' @param quoted Is \code{expr} a quoted expression (with \code{quote()})? This
#'   is useful if you want to save an expression in a variable.
#'
#' @return `lineage_flowOutput()` returns a `shiny.tag.list` holding the HTML
#'   element and dependencies that place the lineage widget in a Shiny UI.
#'   `renderLineageFlow()` returns a `shiny.render.function` to assign to an
#'   `output` slot; Shiny calls it to render the widget `expr` produces.
#'
#' @name lineage_flow-shiny
#'
#' @examples
#' if (interactive() && requireNamespace("shiny", quietly = TRUE)) {
#'   library(shiny)
#'
#'   ui <- fluidPage(
#'     lineage_flowOutput("lineage", height = "600px")
#'   )
#'   server <- function(input, output, session) {
#'     output$lineage <- renderLineageFlow(lineage_example())
#'   }
#'   shinyApp(ui, server)
#' }
#' @export
lineage_flowOutput <- function(outputId, width = '100%', height = '400px'){
  htmlwidgets::shinyWidgetOutput(outputId, 'lineage_flow', width, height, package = 'dplyneage')
}

#' @rdname lineage_flow-shiny
#' @export
renderLineageFlow <- function(expr, env = parent.frame(), quoted = FALSE) {
  if (!quoted) { expr <- substitute(expr) }
  htmlwidgets::shinyRenderWidget(expr, lineage_flowOutput, env, quoted = TRUE)
}
