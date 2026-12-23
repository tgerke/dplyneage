# 0009. Tables shift by half a row or less to keep lines apart

Date: 2026-12-23. Status: accepted.

## Context

`layout_positions()` centers every layer on the tallest one, and rows are 33 px high in every table, so rows of neighboring tables are often exactly level. When a line leaves a table on the level where another line enters the next table, the two look like one line. In the 120-column case from [decision 0008](0008-fold-unchanged-columns-in-the-drawing.md), `VAR002` seemed to feed `D2`, but it feeds `D1`. Of 300 random dplyr pipelines, 134 had at least one such pair. The diagrams in the README and the articles had none.

## Decision

As a diagram opens, `rowOffsets()` in `inst/htmlwidgets/lineage_flow.js` goes through the tables from left to right. If an unrelated line would come in within a quarter row of a row that has a line of its own, the table moves by half a row, or by less where half a row would meet other lines. A line that runs on behind the table is kept off all of its rows, and a line that would run through a label counts too. Three kinds of table stay where they are: those joined only by straight lines, those without columns, and those stacked less than a row apart by hand, which could end up overlapping.

`computeLaneFractions()` decides where each line turns. All lines entering a layer share the gap in front of it. Lines that run up turn first, the top row leftmost, and lines that run down follow, the top row rightmost. A line that skips a layer turns in that gap as well, so no line turns behind a table.

Tables are moved once. Where the lines turn is worked out again after a fold opens or closes and after a table is dragged. The SVG fallback draws curves, which never run level with each other, so its tables stay put.

## Alternatives considered

Changing only the order in which the lines turn would leave every table in place. With the order above and no table moved, 118 of the 323 graphs measured below still had a wrong join. No order can fix them all, because the constraints can form a cycle, as in `mutate(e = a + b)`.

A search for the order with the fewest crossings left 4% fewer than the sort does. That is too little for the extra code, which would run on every drag.

Checking all rows, and not only those that lines enter, was meant to cover the rows that appear when a fold opens. It moved more tables and left the same number of wrong joins.

Moving the tables in R, next to `layout_positions()`, would keep the layout in one place. R does not know which rows and edges are drawn, though, because folding and merging happen in the browser.

## How it was decided and checked

An LLM coding assistant (Claude Code) found the problem in the pictures made for decision 0008. The maintainer asked for a fix, and the assistant chose the design from the measurements below.

They cover 323 graphs: 17 from the README and the articles, 6 states of the three cases in decision 0008, and the 300 random pipelines, traced by the pure-R engine. The positions of lines and rows were computed, and matched the ones Chrome draws.

| | Before | After |
|---|---|---|
| Graphs with a wrong join as they open | 135 | 0 |
| Fold states with a wrong join, of 1,213 | 505 | 22 |
| Points where lines cross | 36,534 | 26,182 |
| Lines that turn behind a table | 948 | 0 |
| Tables moved, of 1,435 | | 461 |

Text sizes in the three cases stayed the same. The Node tests cover both functions, and `expect_lines_apart()` in `tests/browser/helper-browser.R` checks the lines on the rendered page.

## Revisit if

Diagrams get more than about 50 lines entering one layer, which is where they start to touch in the 134 px they can turn in. Also if someone who places tables by hand needs the exact positions, which would call for an argument, or if a new React Flow version changes how far its lines run level next to a table.
