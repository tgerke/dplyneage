# 0008. Long tables fold their unchanged columns, in the drawing only

Date: 2026-12-23. Status: accepted.

## Context

`lineage_flow()` fits the whole graph into view when it opens, so the tallest table sets the size of the text. At 1200 x 600 with `include_indirect = TRUE`, an ADSL-sized output (36 columns from `dm`, `ex`, and `ds`) opened with 4.9 px text and a 120-column table with 1.6 px. Most of those columns are passed along as they are: 23 of the 36, and 117 of the 120. Most of the edges were repeats, too. R connects each filter, join, grouping, or sort column to every output column, so 178 of the 214 edges in the first case came from 5 columns.

## Decision

A table with more than 15 columns opens with its unchanged columns folded into one row at the top, which a click or the Enter key opens. A column is unchanged when every direct edge on it is an `identity` edge between two columns of the same name. The name has to match because a rename is classed `identity` as well. Outside a source table, the column also has to arrive from somewhere. That keeps `n()` columns in view: they have no source, so no edge marks them as new. Columns that compute another column, or that filter, join, group, or sort a table, stay visible, and so does any column with an unclassified edge, which is what `create_column_edge()` makes. `findFolds()` in `inst/htmlwidgets/lineage_flow.js` holds the rule.

The limit of 15 comes from the layout. A 44 px header and 15 rows of 33 px add up to 539 px, about what fits a 600 px widget at full size. The `fold_over` argument changes it.

Each indirect source draws one dashed edge into the table's header. Folding and merging both happen in the browser and in the SVG fallback. The payload, `lineage_edges()`, and the exports keep every column and edge, and a trace walks the full lineage before it lights up what is drawn.

## Alternatives considered

The mock-up that started this work pointed indirect edges at an "(all rows)" row in the target table. That costs a row in every table and looks like a column that does not exist. The header already stands for the whole table.

The fold row was also prototyped at the bottom of the table. At the top it stays under the pointer when it opens, and a second click closes it. At the bottom it would move away by as many rows as it opened.

Folding every table whatever its length was measured on a 12-table pipeline. Its width sets the zoom, so the text stayed as small and columns were hidden for no gain. The column search is for that case.

Showing columns only once a table is expanded, as DataHub does, would hide the computed columns too, and those are what a column-level diagram is for.

## How it was decided and checked

An LLM coding assistant (Claude Code) compared the widget with other lineage tools, measured the cases above, and proposed the rule, the limit, and the header edges with a clickable prototype. The maintainer approved that plan before any of it was built.

On the ADSL-sized output, the 120-column table, and a 12-table pipeline, `lineage_edges()`, `lineage_tables()`, `lineage_json()`, `lineage_graphml()`, and `lineage_mermaid()` were compared with the commit before the change. They were identical, and `lineage_diff()` was empty. The first case now opens with 9.6 px text and 21 drawn edges, and the second with 21 px and 15. The Node tests in `srcjs/tests/lineage_flow.test.js` cover the rule case by case, and `tests/browser/test-folding.R` checks the rendered widget.

## Revisit if

R starts to record that an `identity` edge is a rename, which would replace the comparison of names. Also if hand-built edges gain a way to state their transformation, since those diagrams could then fold, or if users keep setting `fold_over` to some other number.
