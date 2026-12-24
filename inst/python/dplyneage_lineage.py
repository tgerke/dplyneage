"""Column-level lineage extraction for dplyneage.

Built on sqlglot's purpose-built lineage module, which handles scope
resolution, alias expansion, CTE trace-through, set operations, and
(given a schema) star expansion and unqualified column attribution.
"""

from sqlglot import exp, parse_one
from sqlglot.dialects import BigQuery, ClickHouse, Hive, Presto
from sqlglot.dialects.dialect import Dialect
from sqlglot.errors import SqlglotError
from sqlglot.lineage import lineage
from sqlglot.optimizer.normalize_identifiers import normalize_identifiers
from sqlglot.optimizer.qualify import qualify
from sqlglot.optimizer.qualify_tables import qualify_tables
from sqlglot.optimizer.scope import Scope, traverse_scope
from sqlglot.schema import MappingSchema


def _table_name(table):
    """Qualified table name: catalog.db.name for whichever parts exist."""
    return ".".join(part.name for part in table.parts if part.name)


def _spell_names(entries, tree, dialect, exact_names):
    """Yield the (table name parts, columns) entries of a schema with each
    name spelled the way `tree`, a query with folded names, spells it.

    A schema can't say which of its names need quotes, so the query decides,
    and columns it never reads follow the rest of their table. Two kinds of
    names say nothing about how a table spells its own: the aliases the query
    hands out, and a bare name that is listed as it stands elsewhere. Where
    the query gives no clue, `exact_names` says whether names need quotes.
    """
    read, aliases = set(), set()
    for identifier in tree.find_all(exp.Identifier):
        is_alias = isinstance(identifier.parent, (exp.Alias, exp.TableAlias))
        (aliases if is_alias else read).add(identifier.name)
    from_tables = read - aliases
    listed = {name for parts, cols in entries for name in [*parts, *cols]}

    def spellings(name):
        """`name` quoted, bare, and as the query reads it (None if it doesn't)"""
        bare = normalize_identifiers(name, dialect=dialect).name
        quoted = exp.to_identifier(name, quoted=True)
        quoted = normalize_identifiers(quoted, dialect=dialect).name
        if name in read:
            # bigquery folds quoted names too, but not those of qualified
            # tables, which sqlglot only recognizes inside a query
            quoted = name
        if quoted in from_tables:
            return quoted, bare, quoted
        if bare in from_tables and bare not in listed:
            return quoted, bare, bare
        return quoted, bare, quoted if quoted in read else None

    for parts, cols in entries:
        names = {name: spellings(name) for name in [*parts, *cols]}
        clues = [
            found != bare for quoted, bare, found in names.values()
            if found and quoted != bare
        ]
        needs_quotes = any(clues) if clues else exact_names
        spelled = {
            name: found or (quoted if needs_quotes else bare)
            for name, (quoted, bare, found) in names.items()
        }
        yield (
            [spelled[part] for part in parts],
            {spelled[col]: type_ for col, type_ in cols.items()},
        )


def _normalize_schema(schema, tree, dialect, exact_names):
    """Accept {table: [col, ...]} or {table: {col: type}}, with optionally
    qualified table keys ("db.table"); return (nested sqlglot schema, warning).
    See _spell_names() for the other arguments.

    sqlglot's MappingSchema requires every table at the same nesting depth,
    so a schema mixing qualified and unqualified names is dropped with a
    warning rather than raising mid-extraction.
    """
    if not schema:
        return None, None
    depths = set()
    entries = []
    for table, cols in schema.items():
        if isinstance(cols, dict):
            coldict = cols
        else:
            if isinstance(cols, str):
                cols = [cols]
            coldict = {str(col): "unknown" for col in cols}
        # A file-path table ("/data/orders.csv") is one identifier: its
        # dots are not db.table qualification
        name = str(table)
        parts = [name] if "/" in name or "\\" in name else name.split(".")
        depths.add(len(parts))
        entries.append((parts, coldict))
    if len(depths) > 1:
        return None, (
            "Schema mixes qualified and unqualified table names; sqlglot "
            "needs a uniform nesting depth, so the schema was ignored."
        )
    nested = {}
    for parts, coldict in _spell_names(entries, tree, dialect, exact_names):
        node = nested
        for part in parts[:-1]:
            node = node.setdefault(part, {})
        node[parts[-1]] = coldict
    return (nested or None), None


def _cte_names(expression):
    return {cte.alias_or_name for cte in expression.find_all(exp.CTE)}


def _branch_scopes(scope):
    """Scopes of a set operation's branches (`union_scopes` until 30.19)."""
    if hasattr(scope, "set_operation_scopes"):
        return scope.set_operation_scopes
    return scope.union_scopes


def _is_lateral_query(source):
    """LATERAL (SELECT ...) or CROSS APPLY (SELECT ...), not a function."""
    return isinstance(source, exp.Lateral) and isinstance(source.this, exp.Subquery)


def _inner_name(query, inner, name):
    """What `inner` calls column `name` of the query or alias around it.
    `LATERAL (...) AS l(name)` and the branches of a set operation go by
    position, except in UNION BY NAME."""
    names = query.alias_column_names or query.named_selects
    inner_names = inner.named_selects
    if (
        name not in names
        or "*" in inner_names
        or len(inner_names) != len(names)
        or query.args.get("by_name")
    ):
        return name
    return inner_names[names.index(name)]


def _known_columns(source, schema):
    """Column names a FROM/JOIN source offers, or None if any are unknown."""
    if isinstance(source, exp.Table):
        try:
            names = schema.column_names(source)
        except SqlglotError:
            names = []
        # generate_series(1, 9) AS g(n) declares its own
        return set(names or source.alias_column_names) or None
    if source.outer_columns:
        return set(source.outer_columns)
    branches = _branch_scopes(source)
    if branches:
        return _known_columns(branches[0], schema)
    query = source.expression
    if _is_lateral_query(query):
        query = query.this
    # An UNNEST() without declared columns names its one column by its alias
    names = set(query.named_selects) or {query.alias}
    if "*" in names:
        inner = [
            _known_columns(read, schema)
            for _, read in source.selected_sources.values()
        ]
        if not inner or None in inner:
            return None
        names = names.union(*inner)
    return names


def _source_levels(scope, schema):
    """What a bare name in `scope` can refer to: a list of (alias, known
    columns) pairs for its own sources, followed by one such list for each
    enclosing query when the scope is a correlated subquery."""
    levels = []
    while scope:
        level = []
        for name, (node, source) in scope.selected_sources.items():
            while node.alias != name and node.parent:
                node = node.parent
            alias = node.args.get("alias")
            level.append((alias and alias.this, _known_columns(source, schema)))
        levels.append(level)
        scope = scope.parent if getattr(scope, "can_be_correlated", False) else None
    return levels


def _column_owner(name, levels):
    """(alias, certain) of the one source a bare column name can come from.
    Certain when that source is known to have the column, a guess when it is
    the only one whose columns are unknown; (None, False) otherwise."""
    for level in levels:
        having = [alias for alias, columns in level if columns and name in columns]
        unknown = [alias for alias, columns in level if columns is None]
        if having or unknown:
            owners = having or unknown
            return (owners[0], bool(having)) if len(owners) == 1 else (None, False)
    return None, False


def _read_source(scope, col):
    """The table or scope a qualified column reads: one of its own query's
    sources or, in a correlated subquery, one of an enclosing query's."""
    while scope.parent and col.table not in scope.sources:
        scope = scope.parent
    return scope.sources.get(col.table)


def _own_columns(node, select):
    """Columns under `node` that belong to `select`, not to a subquery."""
    return [
        col for col in node.find_all(exp.Column)
        if col.find_ancestor(exp.Select) is select
    ]


def _merged_keys(select, sources):
    """What each USING key of a query merges, by the name of the key: a list
    with one item for each side of its joins, the aliases of the tables that
    could be that side. `sources` holds the query's own (alias, known columns)
    pairs. A table known not to have the key is left out, since sqlglot would
    reject the query."""
    sources = {alias.name: (alias, columns) for alias, columns in sources}
    merged = {}

    def read(item):
        tables = []
        if item.alias_or_name in sources:
            tables = [sources[item.alias_or_name]]
        elif isinstance(item, exp.Subquery):
            # Parentheses around tables, not around a query
            tables = read(item.this)
        return join_all(item, tables)

    def join_all(item, left):
        for join in item.args.get("joins") or []:
            if join.kind in ("SEMI", "ANTI"):
                continue
            right = read(join.this)
            for key in join.args.get("using") or []:
                sides = merged.setdefault(key.name, [])
                for side in (left, right):
                    known = [alias for alias, cols in side if cols and key.name in cols]
                    aliases = known or [alias for alias, cols in side if cols is None]
                    # A key merged before is one column from then on
                    before = any(alias in seen for seen in sides for alias in aliases)
                    if aliases and not before:
                        sides.append(aliases)
            left = left + right
        return left

    first = select.find(exp.From)
    if first:
        items = [first.this, *(select.args.get("laterals") or [])]
        join_all(select, [table for item in items for table in read(item)])
    return merged


def _coalesce(name, aliases):
    """A USING key of several tables, the way sqlglot writes it."""
    cols = [exp.column(name.copy(), table=alias.copy()) for alias in aliases]
    return exp.func("COALESCE", *cols)


def _is_window_function(func):
    """Is this aggregate the function of an OVER clause, not part of one?"""
    window = func.find_ancestor(exp.Window, exp.Select)
    return isinstance(window, exp.Window) and window.this.find(exp.AggFunc) is func


def _sorts_by_output(col, order, dialect):
    """Does this name in ORDER BY mean the output column even if a table has a
    column of the same name? If it stands alone it does, as in standard SQL.
    Inside an expression, most databases read the column of the table."""
    alone = any(item.this.unnest() is col for item in order.expressions)
    # These do not, nor do their subclasses Spark, Databricks, and Trino
    return alone or isinstance(dialect, (BigQuery, ClickHouse, Hive, Presto))


def _bind_scope(scope, schema, dialect):
    """Attribute the bare column names of one scope; see _bind_names()."""
    select = scope.expression
    levels = _source_levels(scope, schema)
    # sqlglot can resolve these itself, but does not know that the alias of
    # an UNNEST() names a column
    if all(columns is not None for level in levels for _, columns in level) and not any(
        isinstance(udtf.expression, exp.Unnest) for udtf in scope.udtf_scopes
    ):
        return

    visible = set()
    outer = scope
    while outer:
        visible.update(outer.sources)
        outer = outer.parent
    join_keys = _merged_keys(select, levels[0])
    pseudocolumns = set(getattr(dialect, "PSEUDOCOLUMNS", ()))
    if not select.args.get("connect"):
        pseudocolumns.discard("LEVEL")
    # sqlglot rules out aliases on Oracle, but its ORDER BY and QUALIFY can name one
    alias_clauses = {"order", "qualify"}
    if not getattr(dialect, "DISABLES_ALIAS_REF_EXPANSION", False):
        alias_clauses |= {"group", "having"}
        if not getattr(dialect, "EXPAND_ONLY_GROUP_ALIAS_REF", False):
            alias_clauses |= {"expressions", "where"}
    aliases = {}
    read = {}

    def merge_key(node):
        bare = isinstance(node, exp.Column) and not node.table
        sides = join_keys.get(node.name) if bare else None
        if not sides or node.find_ancestor(exp.Select):
            return node
        # Of several tables, sqlglot takes the one joined last
        return _coalesce(node.this, [aliases[-1] for aliases in sides])

    def bind(col, clause):
        root, *fields = col.parts
        name = root.name
        if fields and (col.table in visible or name in visible):
            if col.table in scope.selected_sources:
                table = col.args["table"]
                first = read.setdefault(col.name, table)
                if first is not None and first.name != table.name:
                    read[col.name] = None
            return
        if (
            name.upper() in pseudocolumns
            or col.find_ancestor(exp.Table, exp.Pivot, exp.Select) is not select
        ):
            return
        if name in join_keys:
            # sqlglot merges these itself, but not in HAVING and QUALIFY, nor in
            # ORDER BY and DISTINCT ON once _columns_behind_star() selects them
            if clause in ("having", "qualify", "order", "distinct"):
                col.replace(merge_key(exp.column(root.copy())))
            return

        table, certain = read.get(name), True
        if table is None:
            table, certain = _column_owner(name, levels)
        target = None
        if clause in alias_clauses and not certain and not fields:
            target = aliases.get(name)
        # An aggregate can't be grouped by, nor aggregated again except by a
        # window function, which can't take another window function either. So
        # there the name has to be a column
        if target is not None and target.find(exp.AggFunc):
            around = col.find_ancestor(exp.AggFunc, exp.Window, exp.Select)
            nested = isinstance(around, exp.AggFunc) and (
                target.find(exp.Window) or not _is_window_function(around)
            )
            if clause == "group" or nested:
                target = None

        if target is not None and not target.find(exp.Column):
            # Nothing to trace, and GROUP BY 2020 would mean the 2020th column
            bound = root.copy()
        elif target is not None:
            # A name that is still ambiguous would clash with its alias again
            bound = target.transform(
                lambda node: node.this
                if isinstance(node, exp.Column)
                and not node.table
                and node.name in aliases
                else node
            )
            if isinstance(bound, (exp.Binary, exp.Predicate)):
                bound = exp.paren(bound, copy=False)
            if col.parent is select:
                bound = exp.alias_(bound, root.copy())
        elif table is not None:
            read[name] = table
            bound = exp.column(root.copy(), table=table.copy())
            if fields:
                bound = exp.Dot.build([bound, *(field.copy() for field in fields)])
        elif not fields and (name in aliases or len(levels) > 1):
            bound = root.copy()
        else:
            return
        col.replace(bound)

    for item in list(select.selects):
        for col in _own_columns(item, select):
            bind(col, "expressions")
        if isinstance(item, exp.Alias):
            aliases[item.alias] = item.this.transform(merge_key)

    outputs = set(select.named_selects)
    for col in _own_columns(select, select):
        node = col
        while node.parent is not select:
            node = node.parent
        clause = node.arg_key
        if clause == "expressions":
            continue
        # ORDER BY and DISTINCT ON can name an output column, which stays bare
        if (
            clause in ("order", "distinct")
            and not col.table
            and col.name in outputs
            and col.find_ancestor(exp.AggFunc, exp.Window, exp.Select) is select
            and (clause == "distinct" or _sorts_by_output(col, node, dialect))
        ):
            continue
        bind(col, clause)


def _columns_behind_star(scope, names, schema):
    """The columns in `names` that a star in `scope` passes on, each
    qualified by the source it comes from, or merged if it is a USING key.
    Leaves out those that several sources could own, and any star that sqlglot
    can expand itself."""
    select = scope.expression
    # udf(x).* spreads out the fields of one value instead
    stars = [
        item for item in select.selects
        if item.is_star and isinstance(item, (exp.Star, exp.Column))
    ]
    # The branches of a set operation have to stay the same width
    if (
        len(stars) != 1
        or scope.pivots
        or isinstance(select.parent, exp.SetOperation)
    ):
        return []
    table = stars[0].table if isinstance(stars[0], exp.Column) else None
    covered = [
        (alias, columns) for alias, columns in _source_levels(scope, schema)[0]
        if not table or alias.name == table
    ]
    if all(columns is not None for _, columns in covered):
        return []
    # * REPLACE (x + 1 AS x) and * RENAME (x AS y) compute or name their own
    taken = set(select.named_selects)
    for key in ("replace", "rename"):
        changed = stars[0].find(exp.Star).args.get(key) or []
        taken.update(item.alias for item in changed)
    merged = {} if table else _merged_keys(select, covered)
    passed = []
    for name, identifier in names.items():
        if name in taken:
            continue
        owner, _ = _column_owner(name, [covered])
        sides = merged.get(name)
        if sides and (owner is not None or all(len(side) == 1 for side in sides)):
            key = _coalesce(identifier, [alias for side in sides for alias in side])
            passed.append(exp.alias_(key, identifier.copy()))
        elif owner is not None:
            passed.append(exp.column(identifier.copy(), table=owner.copy()))
    return passed


def _name_starred_columns(tree, schema):
    """Write out, beside each `SELECT *`, the columns outer queries read
    through it.

    sqlglot expands a star only over a table whose columns it knows, and
    lineage() loses a column behind two unexpanded stars. A star passes
    columns on under their own names, so each one read from above belongs to
    whichever source a bare name would. The star itself stays, since it may
    stand for more than those columns.
    """
    read = {}

    def note(source, identifier):
        # t.$1 reads a column by position
        if isinstance(source, Scope) and isinstance(identifier, exp.Identifier):
            names = read.setdefault(id(source.expression), {})
            names.setdefault(identifier.name, identifier)

    # Queries come after the ones they read from, so start from the end
    for scope in reversed(traverse_scope(tree)):
        select = scope.expression
        if not isinstance(select, exp.Select):
            continue
        for column in _columns_behind_star(scope, read.get(id(select), {}), schema):
            select.append("expressions", column)
        for col in _own_columns(select, select):
            # A column named like its table is a reference to the whole row
            if col.name not in ("*", col.table):
                note(_read_source(scope, col), col.this)
        sources = scope.selected_sources
        for join in select.args.get("joins") or []:
            for key in join.args.get("using") or []:
                note(sources.get(join.alias_or_name, (None, None))[1], key)
                if len(sources) == 2:
                    for _, source in sources.values():
                        note(source, key)


def _bind_names(folded, schema, dialect):
    """Copy of `folded` with the bare column names attributed in every scope
    that reads a table whose columns are unknown.

    Extraction without a schema depends on a guess that sqlglot used to make
    and has since dropped: from 30.22 it leaves such names unattributed, and
    from 30.25 it rejects the whole query when one of them is also spelled
    like an output alias. The guess is made here instead, in the order most
    databases resolve names. A column the query already reads from a source,
    or that a source is known to have, wins; then an earlier output alias;
    then the only source whose columns are unknown. A name that several
    sources could own stays bare, or becomes a plain identifier where a bare
    column would make sqlglot reject the query.
    """
    tree = qualify_tables(folded.copy(), dialect=dialect)
    dialect = Dialect.get_or_raise(dialect)
    for scope in traverse_scope(tree):
        if isinstance(scope.expression, exp.Select):
            _bind_scope(scope, schema, dialect)
    _name_starred_columns(tree, schema)
    return tree


def _fill_named_windows(parsed):
    """Copy each definition in a WINDOW clause into the OVER clauses that
    name it, so its columns count as they would in an inline window.

    sqlglot keeps `OVER w` as a bare name. A definition can extend another
    one, before or after it in the clause: `v AS (w ORDER BY id)`. The
    clause itself is dropped: a window that no function uses has no effect
    on the result, and an output alias in the clause would pass for a
    column. _as_written() undoes all of this for labels.
    """
    # Inner queries come first, because a definition can hold one
    for select in reversed(list(parsed.find_all(exp.Select))):
        windows = select.args.get("windows")
        if not windows:
            continue
        select.set("windows", None)
        select.meta["written"] = {"windows": windows}
        # OVER W can use WINDOW w
        definitions = {window.name.lower(): window for window in windows}
        for window in list(select.find_all(exp.Window)):
            if window.find_ancestor(exp.Select) is not select:
                continue
            # Using each definition once ends a circular reference
            unused = dict(definitions)
            definition = unused.pop(window.alias.lower(), None)
            while definition:
                parts = definition.copy().args
                for part in ("partition_by", "order", "spec"):
                    if parts.get(part) and not window.args.get(part):
                        window.set(part, parts[part])
                        window.meta.setdefault("written", {})[part] = None
                definition = unused.pop(definition.alias.lower(), None)


def _as_written(expression):
    """Copy of `expression` for a label, with its named windows the way the
    query has them."""
    expression = expression.copy()
    for node in expression.find_all(exp.Select, exp.Window):
        for part, value in node.meta.get("written", {}).items():
            node.set(part, value)
    return expression


def list_columns(sql, dialect="duckdb"):
    """Return the distinct column names referenced anywhere in a query."""
    parsed = parse_one(sql, dialect=dialect)
    return sorted({col.name for col in parsed.find_all(exp.Column) if col.name})


def list_tables(sql, dialect="duckdb"):
    """Return base (non-CTE) table references in a SQL query."""
    parsed = parse_one(sql, dialect=dialect)
    ctes = _cte_names(parsed)
    tables = []
    seen = set()
    for table in parsed.find_all(exp.Table):
        name = _table_name(table)
        # CTE references are always unqualified, so bare-name matching holds
        if table.name in ctes or name in seen:
            continue
        seen.add(name)
        tables.append(
            {
                "name": name,
                "alias": table.alias or None,
                "qualified_name": table.sql(dialect=dialect),
            }
        )
    return tables


def _leaves(node):
    if not node.downstream or _is_lateral_query(node.source):
        yield node
        return
    for child in node.downstream:
        yield from _leaves(child)


def _node_sources(node, name, qualified, dialect):
    """Collect the base-table source columns under a lineage node."""
    pairs = []
    # lineage() goes no further than a star over another query, and gives a
    # lateral subquery's columns every source its clauses mention
    untraced = False
    for leaf in _leaves(node):
        untraced = untraced or leaf.name == "*" or _is_lateral_query(leaf.source)
        # Leaves whose source is not a real table (e.g. literals, values
        # clauses) contribute no lineage edge.
        if not isinstance(leaf.source, exp.Table):
            continue
        # leaf.name renders the column as a SQL identifier, which keeps
        # dialect quoting ('orders."amount"') on dialects where sqlglot
        # won't normalize it away; parse rather than split on "."
        try:
            col = exp.to_column(leaf.name, dialect=dialect).name
        except SqlglotError:
            col = leaf.name.split(".")[-1]
        pairs.append((_table_name(leaf.source), col))
    if untraced:
        root = traverse_scope(qualified)[-1]
        pairs.extend(_scope_output_sources(root, name, set()))
    return [
        {"table": table, "column_name": col} for table, col in dict.fromkeys(pairs)
    ]


_KIND_RANK = {"identity": 0, "transformation": 1, "aggregation": 2}


def _classify(expr):
    """Coarse kind of one select expression (identity / aggregation /
    transformation), mirroring OpenLineage's transformation types."""
    if isinstance(expr, exp.Column):
        return "identity"
    if expr.find(exp.AggFunc):
        return "aggregation"
    return "transformation"


def _select_info(expression, named, dialect):
    """Map each output column name to its defining expression SQL and its
    kind, read from the outermost select list as written. The names come from
    `named`, the same query with its names folded."""
    try:
        labels = _as_written(expression).selects
        selects = zip(expression.selects, labels, named.selects)
    except Exception:
        return {}
    info = {}
    for select, label, output in selects:
        info[output.alias_or_name] = {
            "expression": label.unalias().sql(dialect=dialect),
            "type": _classify(select.unalias()),
        }
    return info


def _hop_expression(node):
    expr = node.expression
    return expr.this if isinstance(expr, exp.Alias) else expr


def _lateral_item(node, dialect):
    """What a lateral subquery computes for one of its columns, or None when
    it passes one through. lineage() does not look inside them."""
    if not _is_lateral_query(node.source):
        return None
    query = node.source.this
    name = exp.to_column(node.name, dialect=dialect).name
    name = _inner_name(node.source, query, name)
    for item in query.selects:
        if item.alias_or_name == name:
            item = item.unalias()
            return None if isinstance(item, (exp.Column, exp.Star)) else item
    return None


def _computes(node):
    """Does this lineage hop compute something?

    to_node() gives every real select-item hop a trimmed Select as its
    `source`. Set-operation roots carry the SetOperation instead (their
    `expression` is only the left branch's item), and leaves plus star
    children have `expression is source` (a Table, a derived Select, a
    Values, a Placeholder). Those all pass through; a select item that
    is not a bare column or star computes.
    """
    if node.expression is node.source or not isinstance(node.source, exp.Select):
        return False
    expr = _hop_expression(node)
    return not isinstance(
        expr, (exp.Column, exp.Star, exp.Select, exp.SetOperation)
    )


def _unqualified_sql(expr, dialect):
    """Render without table qualifiers, and with names as the query spells
    them, so inner-hop labels read like the as-written outer ones.
    _as_written() copies; the Node tree is untouched."""
    expr = _as_written(expr).transform(
        lambda n: exp.column(n.this) if isinstance(n, exp.Column) else n
    )
    for identifier in expr.find_all(exp.Identifier):
        for arg, value in identifier.meta.get("written", {}).items():
            identifier.set(arg, value)
    return expr.sql(dialect=dialect)


def _computed_kind(node, dialect):
    """(kind, expression) of the outermost hop below `node` that computes.

    Design rule, chosen to match dplyneage's R walkers rather than
    inherited from sqlglot: identity hops are transparent, so a column
    that passes unchanged through outer projections (dbplyr's nested
    selects for chained mutates, duckplyr's SELECT * wrappers, a CTE read
    back by name) keeps the kind and expression of the hop that computed
    it. Across set-operation branches, aggregation outranks
    transformation. None when every hop passes through.
    """
    best = None
    for child in node.downstream:
        if _computes(child):
            expr = _hop_expression(child)
        else:
            expr = _lateral_item(child, dialect)
        if expr is not None:
            found = (_classify(expr), _unqualified_sql(expr, dialect))
        else:
            found = _computed_kind(child, dialect)
        if found and (best is None or _KIND_RANK[found[0]] > _KIND_RANK[best[0]]):
            best = found
    return best


def _resolve_column(scope, col, seen):
    """Base-table (table, column) pairs behind one column reference."""
    source = _read_source(scope, col)
    if isinstance(source, exp.Table):
        return [(_table_name(source), col.name)]
    if isinstance(source, Scope):
        return _scope_output_sources(source, col.name, seen)
    return []


def _scope_output_sources(scope, name, seen):
    """Base-table columns behind output column `name` of a derived table,
    CTE, or set-operation scope, following nested scopes recursively. One
    that arrives through a star sqlglot could not expand is reported as
    column "*" of each table the star reads."""
    key = (id(scope), name)
    if key in seen:
        return []
    seen.add(key)
    query = scope.expression
    inner = [scope.sources[""]] if _is_lateral_query(query) else _branch_scopes(scope)
    if inner:
        pairs = []
        for branch in inner:
            inner_name = _inner_name(query, branch.expression, name)
            pairs.extend(_scope_output_sources(branch, inner_name, seen))
        return pairs
    for item in query.selects:
        if item.alias_or_name == name:
            pairs = []
            for col in item.find_all(exp.Column):
                pairs.extend(_resolve_column(scope, col, seen))
            return pairs
    pairs = []
    stars = {
        item.table if isinstance(item, exp.Column) else None
        for item in query.selects
        if item.is_star
    }
    for alias, (_, source) in scope.selected_sources.items():
        if alias in stars or None in stars:
            if isinstance(source, exp.Table):
                pairs.append((_table_name(source), "*"))
            else:
                pairs.extend(_scope_output_sources(source, name, seen))
    return pairs


def _resolve_bare_name(scope, col, schema, dialect):
    """Base-table (table, column) pairs behind a name that sqlglot left without
    a table. In ORDER BY it leaves every name that is also an output column.
    It resolves HAVING and QUALIFY in a step of their own, which it skips on
    Oracle. Before 30.22 that step also missed names in queries without a
    schema. In these clauses the name is a column of one source, or of several
    if it is a USING key, or else an output column."""
    query = scope.expression
    clause = col
    while clause.parent is not query:
        clause = clause.parent
    if clause.arg_key not in ("having", "qualify", "order"):
        return []
    name = col.name
    is_output = name in query.named_selects
    if (
        is_output
        and clause.arg_key == "order"
        and _sorts_by_output(col, clause, dialect)
    ):
        return _scope_output_sources(scope, name, set())
    for level in _source_levels(scope, schema):
        owners = [alias for alias, columns in level if columns and name in columns]
        if owners:
            cols = [exp.column(name, table=alias.copy()) for alias in owners]
            return [
                pair for col in cols for pair in _resolve_column(scope, col, set())
            ]
        if is_output:
            return _scope_output_sources(scope, name, set())
    return []


def _scope_containers(scope):
    """(node, kind) pairs for the clauses of one scope that shape its
    result without projecting: WHERE/HAVING/QUALIFY (filter), GROUP BY
    (group_by), ORDER BY and window ORDER BY (sort), JOIN ON (join). ORDER
    BY inside WITHIN GROUP is an argument of an ordered-set aggregate,
    already a direct source, and is not a window, so it is never collected."""
    expr = scope.expression
    containers = []
    for key, kind in (
        ("where", "filter"),
        ("having", "filter"),
        ("qualify", "filter"),
        ("group", "group_by"),
        ("order", "sort"),
    ):
        node = expr.args.get(key)
        if node is not None:
            containers.append((node, kind))
    # find_all() because duckdb 2.0 parenthesizes joins: FROM (a JOIN b ON ..)
    for join in expr.find_all(exp.Join):
        on = join.args.get("on")
        if on is not None and join.find_ancestor(exp.Select) is expr:
            containers.append((on, "join"))
    for window in expr.find_all(exp.Window):
        order = window.args.get("order")
        if order is not None and window.find_ancestor(exp.Select) is expr:
            containers.append((order, "sort"))
    return containers


def _indirect_refs(qualified, schema, dialect):
    """Columns referenced in WHERE/HAVING/QUALIFY/JOIN ON/GROUP BY/ORDER BY,
    window ORDER BY included, resolved to base tables. `schema` is None if the
    query could not be qualified; names without a table are then left alone.

    These shape the result without appearing in it (OpenLineage's
    "indirect" lineage). Each scope's clauses resolve through that scope's
    own sources: a base table attributes directly, and a derived table or
    CTE is followed to the base columns behind the referenced output
    column, so a filter on a computed column lands on the columns it was
    computed from rather than on a phantom column of the base table.
    """
    try:
        scopes = traverse_scope(qualified)
    except SqlglotError:
        return []
    dialect = Dialect.get_or_raise(dialect)
    refs = []
    seen = set()
    for scope in scopes:
        expr = scope.expression
        if not isinstance(expr, (exp.Select, exp.SetOperation)):
            continue
        for node, kind in _scope_containers(scope):
            for col in node.find_all(exp.Column):
                # Columns of a subquery nested in the clause belong to
                # that subquery's scope, which is visited on its own
                if col.find_ancestor(exp.Select, exp.SetOperation) is not expr:
                    continue
                if isinstance(expr, exp.SetOperation):
                    # It can only be sorted by its output columns, but sqlglot
                    # may take the name for a column of an enclosing query
                    pairs = _scope_output_sources(scope, col.name, set())
                elif schema is None or col.table:
                    pairs = _resolve_column(scope, col, set())
                else:
                    pairs = _resolve_bare_name(scope, col, schema, dialect)
                for table, column in pairs:
                    key = (table, column, kind)
                    if key in seen:
                        continue
                    seen.add(key)
                    refs.append(
                        {"table": table, "column_name": column, "kind": kind}
                    )
    return refs


def extract_lineage(
    sql, dialect="duckdb", schema=None, include_indirect=False, exact_names=False
):
    """Extract column-level lineage from a SQL query. `exact_names` says that
    `schema` spells names as the database stores them.

    Returns a dict with:
      tables:   base table references
      columns:  [{output_name, expression, sources: [{table, column_name}]}]
      warnings: human-readable notes about anything that could not be traced
      indirect: (only with include_indirect) [{table, column_name, kind}]
    """
    parsed = parse_one(sql, dialect=dialect)
    _fill_named_windows(parsed)
    for identifier in parsed.find_all(exp.Identifier):
        identifier.meta["written"] = dict(identifier.args)
    # Fold names once, the way the database would, and compare them exactly
    # from then on: sqlglot takes the names in a schema, and the one passed to
    # lineage(), for bare ones and would fold them away from a quoted match
    folded = normalize_identifiers(parsed.copy(), dialect=dialect)
    schema, schema_warning = _normalize_schema(schema, folded, dialect, exact_names)
    dialect = f"{dialect}, normalization_strategy=case_sensitive"
    warnings = []
    if schema_warning:
        warnings.append(schema_warning)

    # Qualify (with schema when available) so stars expand and unqualified
    # columns resolve to their tables. Go on without if that fails.
    tree = folded
    try:
        known = MappingSchema(schema or {}, dialect=dialect)
        tree = _bind_names(folded, known, dialect)
        qualified = qualify(
            tree.copy(),
            schema=schema,
            dialect=dialect,
            validate_qualify_columns=False,
        )
    except SqlglotError as err:
        warnings.append(f"Could not fully qualify query: {err}")
        qualified, known = folded, None

    output_names = qualified.named_selects
    if "*" in output_names:
        output_names = [name for name in output_names if name != "*"]
        warnings.append(
            "Query selects '*' but no schema is available to expand it; "
            "starred columns are omitted. Pass a dbplyr table or supply "
            "`schema` to expand them."
        )

    # Prefer the expression as written; star-expanded columns only exist in
    # the qualified tree
    info = _select_info(qualified, qualified, dialect)
    info.update(_select_info(parsed, folded, dialect))

    columns = []
    for name in output_names:
        details = info.get(name, {"expression": name, "type": None})
        col_info = {
            "output_name": name,
            "expression": details["expression"],
            "type": details["type"],
            "sources": [],
        }
        try:
            node = lineage(name, tree.copy(), schema=schema, dialect=dialect)
        except SqlglotError as err:
            warnings.append(f"Could not trace column '{name}': {err}")
        else:
            col_info["sources"] = _node_sources(node, name, qualified, dialect)
            # A root that only passes a column through (or a set-operation
            # root) takes the kind of the outermost hop that computed it
            if not _computes(node):
                computed = _computed_kind(node, dialect)
                if computed:
                    col_info["type"], col_info["expression"] = computed
        columns.append(col_info)

    result = {
        "tables": list_tables(sql, dialect=dialect),
        "columns": columns,
        "warnings": warnings,
    }
    if include_indirect:
        result["indirect"] = _indirect_refs(qualified, known, dialect)
    return result
