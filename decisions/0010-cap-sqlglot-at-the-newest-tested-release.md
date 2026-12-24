# 0010. Cap sqlglot at the newest tested release

Date: 2026-12-24. Status: accepted.

## Context

dplyneage declared `sqlglot>=26.0.0` through `reticulate::py_require()`, with no upper end. When reticulate manages Python, which is the default, a new environment gets the newest sqlglot, tested or not. sqlglot raises its minor version for [backwards-incompatible changes](https://github.com/tobymao/sqlglot#versioning), and it released 11 more minor versions in the six weeks after 30.30.0.

In October 2026 that broke the CRAN release, 0.3.1. sqlglot 30.22 stopped guessing which table a bare column name belongs to when a query comes without a schema, and 30.25 began to reject some of those queries. Of 382 test queries without a schema, 0.3.1 loses edges in 76 on current sqlglot, five of them with no warning. Version 0.4.0 makes that guess itself (`_bind_names()` in `inst/python/dplyneage_lineage.py`), so this break is repaired. The cap is for the next one.

## Decision

`sqlglot_requirement` in `R/zzz.R` is `"sqlglot>=26.0.0,<30.42"`. On the day of this record, 30.41.0 was the newest release, and the test suite passes on it and on 26.0.0.

`R-CMD-check.yaml` installs the newest sqlglot regardless of the range. It runs every Monday as well as on pushes and pull requests, so it shows whether the end can move up. `test-coverage.yaml` and `pkgdown.yaml` install the range. That way one job tests the version users get, and the website is built with it.

Each dplyneage release moves the end to the newest sqlglot that passes. The number is also in those two workflows, in `vignettes/python-integration.Rmd`, and in `NEWS.md`.

Someone who points reticulate at a Python of their own can still use a newer sqlglot. reticulate warns and carries on.

## Alternatives considered

Leaving the range open would give users sqlglot's improvements without waiting for dplyneage. It would also give them the next break, until a repaired version reached CRAN. The improvements matter little here: between 30.18.0 and 30.41.0, 10 of 802 test runs of the 0.4.0 code gained an edge, and 3 (one query in three dialects) lost theirs.

Copying the functions dplyneage calls from an older sqlglot into the package could let users follow new releases safely, so it was tried:

| Copied into the package | Answers on later sqlglot releases |
|---|---|
| Nothing, as 0.3.1 shipped | At least 96% unchanged from 26.0.1 to 30.21. From 30.25, 80% of those without a schema |
| `lineage.py` from 30.18.0 | On 30.41.0, 9% of those without a schema are unchanged, because it relies on the modules around it |
| All 11 modules that do the analysis, from 30.18.0 | No change up to 30.41.0 |
| The same modules from 26.0.1 or 27.0.1 | Python cannot load them from 27.29.0 on |

The third row would have spared 0.3.1 its break. It means shipping 7,912 lines, next to 856 in dplyneage's own module, and it only lasts until sqlglot changes the parsed query those modules read. Version 28.0 did that, and then no SQL is traced at all.

Ending the range at the next major version, `<31`, would not have helped. Everything that broke 0.3.1 arrived in minor releases.

Shipping all of sqlglot would add 187 files to the package, and users would still wait for a dplyneage release to get a newer one.

polyglotSQL, an R package on CRAN, traces column lineage in SQL text without Python and might replace the Python engine for SQL strings one day. Version 0.1.4 does not accept a dbplyr table, and its answers were not compared with sqlglot's for this decision.

## How it was decided and checked

An LLM coding assistant (Claude Code) proposed the cap while preparing 0.4.0. The maintainer asked whether functions copied from an older sqlglot would do instead. The assistant tested that, and the maintainer chose the cap.

The comparison ran 431 queries, each with and without a schema, on 42 sqlglot releases from 26.0.1 to 30.41.0. They cover everyday SQL in five dialects, window functions, joins, and the TPC-H benchmark. The percentages count the answers that match those 0.3.1 gave on 30.18.0, the newest sqlglot when it was released. The scripts are in the maintainer's notes and not in this repository.

reticulate 1.48.0 installs 30.41.0 for this range. With a trial range that ended below 30.40 it installed 30.39.0, although 30.41.0 was out.

No release past the range existed yet, so a copy of 30.41.0 relabeled as 30.42.0 stood in for one. The test suite passes on it, with reticulate's warning that the range is not met. The weekly job should therefore keep working once sqlglot moves on.

## Revisit if

sqlglot keeps its minor releases compatible, or users need a newer sqlglot than the range allows. If another R package asks for a sqlglot outside the range, reticulate cannot start Python in a session that loads both, so a report of that is a reason to look again too.
