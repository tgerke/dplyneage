## Summary

This updates dplyneage from 0.3.1 to 0.4.0. It adds lineage for dtplyr,
duckplyr, and arrow pipelines, and repairs raw SQL input, which lost edges
with current releases of the Python library sqlglot. NEWS.md lists the
breaking changes first.

## R CMD check results

0 errors | 0 warnings | 1 note

* checking HTML version of manual: skipped, because the HTML Tidy that ships
  with macOS is too old. This is specific to the local machine.

## Test environments

* local macOS (aarch64), R 4.6.1, with current CRAN versions of all
  suggested packages, and again without the suggested packages
* GitHub Actions: ubuntu-latest, macos-latest, and windows-latest, all with
  the release version of R

## Reverse dependencies

There are no reverse dependencies.

## Bundled JavaScript

The package ships one pre-built JavaScript bundle,
`inst/htmlwidgets/lib/reactflow/reactflow-bundle.min.js`, which is what
renders the interactive lineage diagrams. It is compiled with webpack from
the sources in `srcjs/` in the GitHub repository linked from DESCRIPTION.
The bundle embeds React (Meta Platforms, Inc. and affiliates) and React
Flow (xyflow GmbH), both MIT licensed. Both copyright holders are listed
in DESCRIPTION with the `cph` role, and the terms are reproduced in
`LICENSE.note`. Minified upstream license headers are preserved next to
the bundle in `reactflow-bundle.min.js.LICENSE.txt`.

## Python and network access

Lineage for dbplyr, dtplyr, and arrow pipelines is computed in R. Raw SQL
and duckplyr frames go through the Python library sqlglot by way of
reticulate, which is a Suggests dependency.

Because reticulate provisions its Python environment on first use, and
that requires network access, nothing in this package starts Python during
a CRAN check. The sqlglot examples, the sqlglot tests, and the code in
`vignette("getting-started")` all depend on `NOT_CRAN` being set, so they
are skipped on CRAN and run in the maintainer's and CI environments. A
vignette rebuilt without `NOT_CRAN` shows that code without its output.
`.onLoad()` calls `reticulate::py_require()` to declare the sqlglot
requirement, which only records it and does no I/O.

`lineage_emit()` sends data only to a server address the user supplies. Its
example is in `\dontrun{}` because it needs a running OpenLineage server,
and its tests, which use a local server from webfakes, are skipped on CRAN.
