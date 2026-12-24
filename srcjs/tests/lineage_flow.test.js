'use strict';

const { describe, test } = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');

// lineage_flow.js is a classic browser script whose only load-time statement
// registers the widget, so a stub HTMLWidgets is all it needs to load in Node
let widgetDef = null;
globalThis.HTMLWidgets = { widget(def) { widgetDef = def; } };
const lf = require(path.join(__dirname, '..', '..', 'inst', 'htmlwidgets', 'lineage_flow.js'));

const NUL = String.fromCharCode(0);
const key = (nodeId, handle) => nodeId + NUL + handle;

function near(actual, expected) {
  assert.ok(Math.abs(actual - expected) < 1e-9, actual + ' is not near ' + expected);
}

// Sets browser globals for the duration of fn (sync or async), then puts
// back whatever was there before
async function withGlobals(overrides, fn) {
  const saved = {};
  for (const name of Object.keys(overrides)) {
    saved[name] = Object.getOwnPropertyDescriptor(globalThis, name);
    Object.defineProperty(globalThis, name, {
      value: overrides[name], configurable: true, writable: true
    });
  }
  try {
    return await fn();
  } finally {
    for (const name of Object.keys(overrides)) {
      if (saved[name]) {
        Object.defineProperty(globalThis, name, saved[name]);
      } else {
        delete globalThis[name];
      }
    }
  }
}

const fakeReact = {
  createElement(type, props, ...children) {
    return { type, props, children };
  }
};

function edge(id, source, sourceHandle, target, targetHandle, extra) {
  return Object.assign({ id, source, sourceHandle, target, targetHandle }, extra);
}

// An edge classified the way extract_lineage() classifies it
function lineageEdge(source, sourceHandle, target, targetHandle, transformation, expression) {
  const id = [source, sourceHandle, target, targetHandle].join('.');
  return edge(id, source, sourceHandle, target, targetHandle, { data: { transformation, expression } });
}

function table(id, tableType, columns, x, y) {
  return { id, position: { x: x || 0, y: y || 0 }, data: { label: id, tableType, columns } };
}

describe('computeLaneFractions', () => {
  const lanes = (nodes, edges) => lf.computeLaneFractions(nodes, edges);
  // Where on the canvas a line turns. React Flow keeps 20px level at both
  // ends, and its handles stick out of the tables
  const turn = (nodes, e, fraction) => {
    const start = nodes.find((n) => n.id === e.source).position.x + 235;
    const end = nodes.find((n) => n.id === e.target).position.x - 31;
    return start + (end - start) * fraction;
  };

  test('a single target column takes the middle lane', () => {
    const nodes = [table('s', 'source', ['x'], 0), table('t', 'target', ['a'], 400)];
    const fractions = lanes(nodes, [edge('e1', 's', 'x', 't', 'a')]);
    assert.deepEqual(Object.keys(fractions), ['e1']);
    near(fractions.e1, 0.5);
  });

  test('lines that run down turn nearer the target the higher their row, whatever the edge order', () => {
    const nodes = [table('s', 'source', ['x', 'y', 'z'], 0, 0), table('t', 'target', ['a', 'b', 'c'], 400, 200)];
    const fractions = lanes(nodes, [
      edge('c', 's', 'z', 't', 'c'), edge('a', 's', 'x', 't', 'a'), edge('b', 's', 'y', 't', 'b')
    ]);
    near(fractions.a, 0.2 + 0.6 * 3 / 4);
    near(fractions.b, 0.2 + 0.6 * 2 / 4);
    near(fractions.c, 0.2 + 0.6 * 1 / 4);
  });

  test('lines that run up turn nearer the source the higher their row', () => {
    const nodes = [table('s', 'source', ['x', 'y', 'z'], 0, 200), table('t', 'target', ['a', 'b', 'c'], 400, 0)];
    const fractions = lanes(nodes, [
      edge('c', 's', 'z', 't', 'c'), edge('a', 's', 'x', 't', 'a'), edge('b', 's', 'y', 't', 'b')
    ]);
    near(fractions.a, 0.2 + 0.6 * 1 / 4);
    near(fractions.b, 0.2 + 0.6 * 2 / 4);
    near(fractions.c, 0.2 + 0.6 * 3 / 4);
  });

  test('lines that run up turn before the ones that run down', () => {
    const nodes = [
      table('low', 'source', ['x', 'y'], 0, 300), table('high', 'source', ['z', 'w'], 0, -300),
      table('t', 'target', ['a', 'b', 'c', 'd'], 400, 0)
    ];
    const f = lanes(nodes, [
      edge('a', 'high', 'z', 't', 'a'), edge('b', 'high', 'w', 't', 'b'),
      edge('c', 'low', 'x', 't', 'c'), edge('d', 'low', 'y', 't', 'd')
    ]);
    assert.deepEqual(Object.keys(f).sort((p, q) => f[p] - f[q]), ['c', 'd', 'b', 'a']);
  });

  test('edges into the same target column share one lane', () => {
    const nodes = [
      table('s1', 'source', ['x'], 0, 0), table('s2', 'source', ['y'], 0, 200), table('t', 'target', ['a', 'b'], 400, 50)
    ];
    const fractions = lanes(nodes, [
      edge('e1', 's1', 'x', 't', 'a'), edge('e2', 's2', 'y', 't', 'a'), edge('e3', 's2', 'y', 't', 'b')
    ]);
    near(fractions.e1, fractions.e2);
    assert.notEqual(fractions.e1, fractions.e3);
  });

  test('tables in one layer share the gap, so no two of their columns get the same lane', () => {
    const nodes = [
      table('s', 'source', ['x', 'y'], 0, 100), table('t1', 'target', ['a', 'b'], 400, 0), table('t2', 'target', ['c', 'd'], 430, 200)
    ];
    const f = lanes(nodes, [
      edge('a', 's', 'x', 't1', 'a'), edge('b', 's', 'y', 't1', 'b'), edge('c', 's', 'x', 't2', 'c'), edge('d', 's', 'y', 't2', 'd')
    ]);
    assert.deepEqual(Object.values(f).sort().map((v) => Math.round(v * 100)), [32, 44, 56, 68]);
  });

  test('a crowded gap is used from end to end, so the lines in it stay apart', () => {
    const columns = Array.from({ length: 40 }, (_, i) => 'c' + i);
    const nodes = [table('s', 'source', columns, 0, 0), table('t', 'target', columns, 400, 100)];
    const edges = columns.map((c) => edge(c, 's', c, 't', c));
    const f = lanes(nodes, edges);
    const turns = edges.map((e) => turn(nodes, e, f[e.id])).sort((a, b) => a - b);
    turns.slice(1).forEach((x, i) => assert.ok(x - turns[i] > 3, 'only ' + (x - turns[i]) + 'px apart'));
    assert.ok(turns[0] > 235 && turns[39] < 369);
  });

  test('a line that skips a layer turns in the gap before its target, among the others there', () => {
    const nodes = [
      table('s', 'source', ['x'], 0), table('m', 'transform', ['a'], 400), table('t', 'target', ['a', 'x'], 800)
    ];
    const edges = [edge('near', 'm', 'a', 't', 'a'), edge('far', 's', 'x', 't', 'x')];
    const f = lanes(nodes, edges);
    const turns = edges.map((e) => turn(nodes, e, f[e.id]));
    turns.forEach((x) => assert.ok(x > 635 && x < 769, x + ' is outside the last gap'));
    // Together they split it the way two lines from the near table would
    near(Math.abs(turns[0] - turns[1]), 134 * 0.6 / 3);
  });

  test('tables too close for a lane still give a fraction within the line', () => {
    const nodes = [
      table('s', 'source', ['x'], 0), table('m', 'transform', ['a'], 400), table('t', 'target', ['x'], 620), table('u', 'target', ['x'], 900)
    ];
    const f = lanes(nodes, [
      edge('skips', 's', 'x', 't', 'x'), edge('short', 'm', 'a', 't', 'x'), edge('back', 'u', 'x', 'm', 'a')
    ]);
    Object.values(f).forEach((v) => assert.ok(v >= 0 && v <= 1, v + ' is off the line'));
  });

  test('the header and the fold row count as the rows they are drawn as', () => {
    const nodes = [
      table('s', 'source', ['w', 'x', 'y', 'z'], 0, 300),
      table('t', 'target', [lf.FOLD_HANDLE, 'a', 'b'], 400, 0)
    ];
    const f = lanes(nodes, [
      edge('b', 's', 'x', 't', 'b'), edge('table', 's', 'y', 't', lf.TABLE_HANDLE),
      edge('a', 's', 'z', 't', 'a'), edge('fold', 's', 'w', 't', lf.FOLD_HANDLE)
    ]);
    assert.deepEqual(Object.keys(f).sort((p, q) => f[p] - f[q]), ['table', 'fold', 'a', 'b']);
  });

  test('a scalar columns value, as jsonlite unboxes it, is treated as one column', () => {
    const nodes = [table('s', 'source', 'x', 0), table('t', 'target', 'a', 400)];
    near(lanes(nodes, [edge('e1', 's', 'x', 't', 'a')]).e1, 0.5);
  });

  test('a line with a missing table gets no lane, and no edges means no lanes', () => {
    const nodes = [table('t', 'target', ['a'], 400)];
    assert.deepEqual(lanes(nodes, [edge('e1', 'ghost', 'x', 't', 'a'), edge('e2', 't', 'a', 'ghost', 'b')]), {});
    assert.deepEqual(lanes(nodes, []), {});
  });
});

describe('rowOffsets', () => {
  const offsets = (nodes, edges) => ({ ...lf.rowOffsets(nodes, edges) });
  const half = lf.SVG_ROW_H / 2;
  const same = (columns) => (source, target) => columns.map((c) => edge(source + c + target, source, c, target, c));

  test('a table moves half a row when an unrelated line comes in level with one of its rows', () => {
    // Two more rows than its source, so each output row is level with the
    // row above it in the source
    const nodes = [table('s', 'source', ['a', 'b'], 0, 33), table('t', 'target', ['a', 'b', 'c', 'd'], 400, 0)];
    const edges = [...same(['a', 'b'])('s', 't'), edge('c', 's', 'a', 't', 'c'), edge('d', 's', 'b', 't', 'd')];
    assert.deepEqual(offsets(nodes, edges), { s: 0, t: half });
  });

  test('tables joined by straight lines stay level', () => {
    const nodes = [table('s', 'source', ['a', 'b'], 0, 0), table('t', 'target', ['a', 'b'], 400, 0)];
    assert.deepEqual(offsets(nodes, same(['a', 'b'])('s', 't')), { s: 0, t: 0 });
  });

  test('a row no line enters does not count, whatever its column is called', () => {
    ['n', 'constructor'].forEach((column) => {
      const nodes = [table('s', 'source', ['a', 'b'], 0, 0), table('t', 'target', ['b', column], 400, 0)];
      assert.deepEqual(offsets(nodes, same(['b'])('s', 't')), { s: 0, t: 0 });
    });
  });

  test('plain nodes, which have no rows, stay where they are', () => {
    const nodes = ['1', '2', '3'].map((id, i) => ({ id, position: { x: 250 * i, y: 0 }, data: { label: id } }));
    const edges = [['1', '2'], ['2', '3'], ['1', '3']].map(([source, target]) => ({ id: source + '-' + target, source, target }));
    assert.deepEqual(offsets(nodes, edges), { 1: 0, 2: 0, 3: 0 });
  });

  test('a label above a row is kept clear of level lines as well', () => {
    const nodes = [table('s', 'source', ['a'], 0, 0), table('t', 'target', ['x'], 400, 10)];
    const line = edge('e1', 's', 'a', 't', 'x');
    assert.deepEqual(offsets(nodes, [line]), { s: 0, t: 0 });
    assert.deepEqual(offsets(nodes, [{ ...line, label: 'a + 1' }]), { s: 0, t: half });
  });

  test('less than half a row where that would be level with another line', () => {
    // The second source sits half a row off the first, and three eighths of a
    // row would still leave its lines within a quarter row of another's
    const nodes = [
      table('s1', 'source', ['a', 'b'], 0, 0), table('s2', 'source', ['c', 'd', 'e'], 0, 5 * 33 + half),
      table('t', 'target', ['b', 'a', 'x', 'y', 'z', 'd', 'e', 'c'], 400, 0)
    ];
    const edges = [...same(['a', 'b'])('s1', 't'), ...same(['c', 'd', 'e'])('s2', 't')];
    assert.deepEqual(offsets(nodes, edges), { s1: 0, s2: 0, t: -half / 2 });
  });

  test('a line that passes behind a table is kept off all of its rows', () => {
    const nodes = [
      table('s', 'source', ['a'], 0, 0), table('m', 'transform', ['n'], 400, 0), table('t', 'target', ['a'], 800, 0)
    ];
    assert.deepEqual(offsets(nodes, same(['a'])('s', 't')), { s: 0, m: half, t: 0 });
  });

  test('each table is judged against where the ones before it have moved', () => {
    const swap = (s, t) => [edge(s + '1', s, 'a', t, 'b'), edge(s + '2', s, 'b', t, 'a')];
    const nodes = ['t', 'm', 's'].map((id, i) => table(id, 'transform', ['a', 'b'], 800 - 400 * i, 0));
    assert.deepEqual(offsets(nodes, [...swap('s', 'm'), ...swap('m', 't')]), { s: 0, m: half, t: 0 });
  });

  test('tables stacked too closely by hand stay where they are, so they cannot overlap', () => {
    const edges = [...same(['a', 'b'])('s', 't'), edge('c', 's', 'a', 't', 'c'), edge('d', 's', 'b', 't', 'd')];
    const stacked = (space) => {
      const top = table('t', 'target', ['a', 'b', 'c', 'd'], 400, 0);
      return offsets([table('s', 'source', ['a', 'b'], 0, 33), top, table('u', 'target', ['z'], 400, lf.svgNodeHeight(top) + space)], edges);
    };
    assert.deepEqual(stacked(lf.SVG_ROW_H - 1), { s: 0, t: 0, u: 0 });
    assert.deepEqual(stacked(lf.SVG_ROW_H), { s: 0, t: half, u: 0 });
  });

  test('lines with a missing table and tables in one layer are left out', () => {
    const nodes = [table('s', 'source', ['a', 'b'], 0, 0), table('t', 'target', ['b', 'a'], 100, 0)];
    const edges = [edge('e1', 'ghost', 'a', 't', 'a'), edge('e2', 's', 'a', 'ghost', 'a'), edge('e3', 's', 'a', 't', 'a')];
    assert.deepEqual(offsets(nodes, edges), { s: 0, t: 0 });
    assert.deepEqual(offsets([], []), {});
  });
});

describe('visibleRows', () => {
  test('a table with a fold shows its fold row first, and the columns that are not folded away', () => {
    const nodes = [table('s', 'source', ['a', 'b', 'c']), table('t', 'target', ['a'])];
    const rows = (folded) => lf.visibleRows(nodes, { s: ['a', 'c'] }, folded).map((n) => n.data.columns);
    assert.deepEqual(rows({ s: ['a', 'c'] }), [[lf.FOLD_HANDLE, 'b'], ['a']]);
    assert.deepEqual(rows({}), [[lf.FOLD_HANDLE, 'a', 'b', 'c'], ['a']]);
    assert.deepEqual(nodes[0].data.columns, ['a', 'b', 'c']);
  });
});

describe('findFolds', () => {
  // Spread, because deepEqual also compares prototypes and the lookup has none
  const foldsIn = (nodes, edges, foldOver) => ({ ...lf.findFolds(nodes, edges, foldOver) });
  const identity = (source, from, target, to) => lineageEdge(source, from, target, to, 'identity', from);

  test('folds the columns passed along under the same name, in table order', () => {
    const nodes = [table('s', 'source', ['a', 'b', 'c']), table('t', 'target', ['c', 'b', 'a'])];
    const edges = ['a', 'b', 'c'].map((col) => identity('s', col, 't', col));
    assert.deepEqual(foldsIn(nodes, edges, 2), { s: ['a', 'b', 'c'], t: ['c', 'b', 'a'] });
  });

  test('only tables with more columns than the limit fold', () => {
    const nodes = [table('s', 'source', ['a', 'b', 'c']), table('t', 'target', ['a', 'b'])];
    const edges = ['a', 'b'].map((col) => identity('s', col, 't', col));
    assert.deepEqual(foldsIn(nodes, edges, 2), { s: ['a', 'b'] });
    assert.deepEqual(foldsIn(nodes, edges, 3), {});
  });

  test('without a number for a limit nothing folds', () => {
    const nodes = [table('s', 'source', ['a', 'b']), table('t', 'target', ['a', 'b'])];
    const edges = ['a', 'b'].map((col) => identity('s', col, 't', col));
    assert.deepEqual(Object.keys(lf.findFolds(nodes, edges, 0)), ['s', 't']);
    // R's Inf arrives as null, and a payload from before folding has no limit
    assert.deepEqual(foldsIn(nodes, edges, null), {});
    assert.deepEqual(foldsIn(nodes, edges, undefined), {});
  });

  test('a rename is classed identity but stays visible at both ends', () => {
    const nodes = [table('s', 'source', ['a', 'b', 'arm']), table('t', 'target', ['a', 'b', 'trt'])];
    const edges = [identity('s', 'a', 't', 'a'), identity('s', 'b', 't', 'b'), identity('s', 'arm', 't', 'trt')];
    assert.deepEqual(foldsIn(nodes, edges, 0), { s: ['a', 'b'], t: ['a', 'b'] });
  });

  test('a column that is passed along and also computes another stays visible', () => {
    const nodes = [table('s', 'source', ['a', 'b', 'age']), table('t', 'target', ['a', 'b', 'age', 'older'])];
    const edges = [
      identity('s', 'a', 't', 'a'), identity('s', 'b', 't', 'b'), identity('s', 'age', 't', 'age'),
      lineageEdge('s', 'age', 't', 'older', 'transformation', 'age + 1')
    ];
    // t.age itself arrives unchanged, so it folds there
    assert.deepEqual(foldsIn(nodes, edges, 0), { s: ['a', 'b'], t: ['a', 'b', 'age'] });
  });

  test('a column that filters, joins, groups, or sorts a table stays visible', () => {
    ['filter', 'join', 'group_by', 'sort'].forEach((kind) => {
      const nodes = [table('s', 'source', ['a', 'b', 'k']), table('t', 'target', ['a', 'b', 'k'])];
      const edges = [
        identity('s', 'a', 't', 'a'), identity('s', 'b', 't', 'b'), identity('s', 'k', 't', 'k'),
        lineageEdge('s', 'k', 't', 'a', kind), lineageEdge('s', 'k', 't', 'b', kind)
      ];
      assert.deepEqual(foldsIn(nodes, edges, 0), { s: ['a', 'b'], t: ['a', 'b', 'k'] }, kind);
    });
  });

  test('a column with no source, such as n(), stays visible where it is made', () => {
    const nodes = [
      table('s', 'source', ['a', 'b']),
      table('m', 'transform', ['a', 'b', 'n']),
      table('t', 'target', ['a', 'b', 'n'])
    ];
    const edges = [
      identity('s', 'a', 'm', 'a'), identity('s', 'b', 'm', 'b'),
      identity('m', 'a', 't', 'a'), identity('m', 'b', 't', 'b'), identity('m', 'n', 't', 'n')
    ];
    // m makes n and passes it on; t receives it unchanged
    assert.deepEqual(foldsIn(nodes, edges, 0), { s: ['a', 'b'], m: ['a', 'b'], t: ['a', 'b', 'n'] });
  });

  test('one unchanged column is not worth a row', () => {
    const nodes = [table('s', 'source', ['a', 'b']), table('t', 'target', ['a', 'c'])];
    const edges = [identity('s', 'a', 't', 'a'), identity('s', 'b', 't', 'c')];
    assert.deepEqual(foldsIn(nodes, edges, 0), {});
  });

  test('unclassified edges, as in a diagram built by hand, never fold', () => {
    const nodes = [table('s', 'source', ['a', 'b']), table('t', 'target', ['a', 'b'])];
    const edges = [edge('e1', 's', 'a', 't', 'a'), edge('e2', 's', 'b', 't', 'b')];
    assert.deepEqual(foldsIn(nodes, edges, 0), {});
  });

  test('a scalar columns value and a node without data are handled', () => {
    assert.deepEqual(foldsIn([{ id: 'n' }, { id: 'm', data: { columns: 'a' } }], [], 0), {});
  });
});

describe('compactLayout', () => {
  const full = lf.SVG_HEADER_H + 10 * lf.SVG_ROW_H;
  const ten = Array.from({ length: 10 }, (_, i) => 'c' + i);
  const at = (nodes) => Object.fromEntries(nodes.map((n) => [n.id, n.position.y]));

  test('is the identity when nothing folds', () => {
    const nodes = [table('s', 'source', ten)];
    assert.equal(lf.compactLayout(nodes, {}), nodes);
  });

  // R stacks a layer with 60px gaps and centers it on the tallest one
  test('closes the gaps in a layer and keeps the layers centered on each other', () => {
    const small = lf.SVG_HEADER_H + 2 * lf.SVG_ROW_H;
    const tall = full + 60 + small;
    const nodes = [
      table('long', 'source', ten, 0, 0),
      table('below', 'source', ['a', 'b'], 0, full + 60),
      table('out', 'target', ['a', 'b'], 400, (tall - small) / 2)
    ];
    const before = structuredClone(nodes);
    const moved = at(lf.compactLayout(nodes, { long: ten.slice(0, 8) }));

    // Eight columns become one row
    const folded = full - 7 * lf.SVG_ROW_H;
    near(moved.below - moved.long, folded + 60);
    const layerMiddle = (moved.long + moved.below + small) / 2;
    near(layerMiddle, moved.out + small / 2);
    assert.deepEqual(nodes, before);
  });

  test('leaves the other layers where they are', () => {
    const nodes = [table('long', 'source', ten, 0, 0), table('out', 'target', ['a'], 400, 150)];
    const moved = lf.compactLayout(nodes, { long: ten.slice(0, 8) });
    assert.deepEqual(moved[1].position, { x: 400, y: 150 });
    assert.equal(moved[0].position.x, 0);
  });
});

describe('fold labels', () => {
  const columns = ['a', 'b', 'c', 'd'];

  test('count the columns, and name what a trace reaches', () => {
    assert.equal(lf.foldLabel(columns, [], false), '4 unchanged');
    assert.equal(lf.foldLabel(columns, ['b'], false), 'b + 3 unchanged');
    assert.equal(lf.foldLabel(columns, ['b', 'c'], false), '2 of 4 unchanged');
    assert.equal(lf.foldLabel(columns, columns, false), '4 unchanged');
    assert.equal(lf.foldLabel(columns, ['b'], true), 'Fold 4 unchanged');
  });

  test('a list of columns is cut off before it fills the card', () => {
    assert.equal(lf.listColumns(columns), 'a, b, c, d');
    const many = Array.from({ length: 25 }, (_, i) => 'c' + (i + 1));
    assert.equal(lf.listColumns(many), many.slice(0, 20).join(', ') + ', and 5 more');
  });
});

describe('searchColumns', () => {
  const nodes = [
    table('mart', 'target', ['revenue', 'gross_revenue', 'region'], 800, 0),
    table('orders', 'source', ['order_id', 'Revenue', 'Sales.Rep'], 0, 100),
    table('customers', 'source', ['customer_id', 'region'], 0, 0)
  ];
  const found = (query) => lf.searchColumns(nodes, query).map((m) => m.nodeId + '.' + m.column);

  test('puts the whole name first, then names that start with the query', () => {
    assert.deepEqual(found('revenue'), ['orders.Revenue', 'mart.revenue', 'mart.gross_revenue']);
    assert.deepEqual(found('re'), [
      'customers.region', 'orders.Revenue', 'mart.revenue', 'mart.region',
      'orders.Sales.Rep', 'mart.gross_revenue'
    ]);
  });

  test('goes left to right, then top to bottom, among equally good matches', () => {
    assert.deepEqual(found('_id'), ['customers.customer_id', 'orders.order_id']);
    assert.deepEqual(found('region'), ['customers.region', 'mart.region']);
  });

  test('a dot matches the table along with the column', () => {
    assert.deepEqual(found('mart.re'), ['mart.revenue', 'mart.region']);
    assert.deepEqual(found('orders.').length, 3);
  });

  test('a column with a dot in its name is still found by it', () => {
    assert.deepEqual(found('sales.r'), ['orders.Sales.Rep']);
  });

  test('ignores case and outer spaces, and finds nothing for an empty query', () => {
    assert.deepEqual(found(' REGION '), found('region'));
    assert.deepEqual(found('  '), []);
    assert.deepEqual(found('nope'), []);
  });

  test('goes by the name in the table header, which can differ from the id', () => {
    const renamed = [{ id: 't1', position: { x: 0, y: 0 }, data: { label: 'Raw orders', columns: ['id'] } }];
    assert.deepEqual(
      lf.searchColumns(renamed, 'raw orders.i'),
      [{ nodeId: 't1', table: 'Raw orders', column: 'id' }]
    );
    assert.deepEqual(lf.searchColumns(renamed, 't1.i'), []);
  });

  test('leaves the nodes in their own order', () => {
    found('re');
    assert.deepEqual(nodes.map((n) => n.id), ['mart', 'orders', 'customers']);
  });
});

describe('buildDisplay', () => {
  const kind = (transformation, transformations) => ({
    style: { stroke: '#94a3b8', strokeDasharray: '6 4' },
    data: transformations ? { transformation, transformations } : { transformation }
  });

  test('direct edges are drawn as they are', () => {
    const edges = [
      edge('e1', 's', 'x', 't', 'a', { data: { transformation: 'identity' } }),
      edge('e2', 's', 'x', 't', 'b', { data: { transformation: 'aggregation', expression: 'sum(x)' } }),
      // built by hand, so unclassified, even though it is dashed
      edge('e3', 's', 'y', 't', 'a', { style: { strokeDasharray: '5 5' } })
    ];
    const display = lf.buildDisplay(edges);
    assert.equal(display.edges.length, 3);
    display.edges.forEach((drawn, i) => assert.equal(drawn, edges[i]));
    assert.deepEqual(display.drawnAs, { e1: 'e1', e2: 'e2', e3: 'e3' });
    assert.deepEqual({ ...display.tableTargets }, {});
  });

  test('an indirect source is drawn once per target table, into the header', () => {
    const edges = [
      edge('d1', 's', 'x', 't', 'a', { data: { transformation: 'identity' } }),
      edge('i1', 's', 'f', 't', 'a', kind('filter')),
      edge('i2', 's', 'f', 't', 'b', kind('filter')),
      edge('i3', 's', 'g', 't', 'a', kind('join')),
      edge('i4', 's', 'f', 'u', 'a', kind('sort'))
    ];
    const before = structuredClone(edges);
    const display = lf.buildDisplay(edges);
    assert.deepEqual(
      display.edges.map((e) => [e.id, e.source, e.sourceHandle, e.target, e.targetHandle]),
      [
        ['d1', 's', 'x', 't', 'a'],
        ['i1', 's', 'f', 't', lf.TABLE_HANDLE],
        ['i3', 's', 'g', 't', lf.TABLE_HANDLE],
        ['i4', 's', 'f', 'u', lf.TABLE_HANDLE]
      ]
    );
    assert.deepEqual(display.edges[1].style, edges[1].style);
    // Every lineage edge maps to the line that stands for it, so a trace or
    // a hover can light it
    assert.deepEqual(display.drawnAs, { d1: 'd1', i1: 'i1', i2: 'i1', i3: 'i3', i4: 'i4' });
    assert.deepEqual({ ...display.tableTargets }, { t: true, u: true });
    assert.deepEqual(edges, before);
  });

  test('a merged edge collects every kind its members carry', () => {
    const display = lf.buildDisplay([
      edge('i1', 's', 'f', 't', 'a', kind('filter')),
      edge('i2', 's', 'f', 't', 'b', kind('filter', ['filter', 'sort'])),
      edge('i3', 's', 'f', 't', 'c', kind('join'))
    ]);
    assert.equal(display.edges.length, 1);
    assert.deepEqual(display.edges[0].data.transformations, ['filter', 'sort', 'join']);
  });

  test('edges of folded columns meet at the fold row, one per pair of rows', () => {
    const edges = ['a', 'b', 'c'].map((col) => lineageEdge('s', col, 't', col, 'identity', col));
    const ends = (display) => display.edges.map((e) => [e.id, e.sourceHandle, e.targetHandle]);

    const both = lf.buildDisplay(edges, { s: ['a', 'b', 'c'], t: ['a', 'b', 'c'] });
    assert.deepEqual(ends(both), [['s.a.t.a', lf.FOLD_HANDLE, lf.FOLD_HANDLE]]);
    assert.deepEqual(both.edges[0].data.columns, ['a', 'b', 'c']);
    assert.deepEqual(both.drawnAs, { 's.a.t.a': 's.a.t.a', 's.b.t.b': 's.a.t.a', 's.c.t.c': 's.a.t.a' });

    // Folded at one end only, every column keeps its own line
    const one = lf.buildDisplay(edges, { s: ['a', 'b'] });
    assert.deepEqual(ends(one), [
      ['s.a.t.a', lf.FOLD_HANDLE, 'a'],
      ['s.b.t.b', lf.FOLD_HANDLE, 'b'],
      ['s.c.t.c', 'c', 'c']
    ]);
    assert.equal(one.edges[2], edges[2]);
  });

  test('an indirect edge goes to the header even when its target column is folded', () => {
    const display = lf.buildDisplay(
      [lineageEdge('s', 'k', 't', 'a', 'filter'), lineageEdge('s', 'k', 't', 'b', 'filter')],
      { t: ['a', 'b'] }
    );
    assert.deepEqual(display.edges.map((e) => [e.sourceHandle, e.targetHandle]), [['k', lf.TABLE_HANDLE]]);
  });
});

describe('buildAdjacency', () => {
  test('indexes every edge in both directions and keeps its id', () => {
    const adjacency = lf.buildAdjacency([
      edge('e1', 's', 'x', 't', 'a'),
      edge('e2', 's', 'x', 't', 'b'),
      edge('e3', 's', 'y', 't', 'a')
    ]);
    assert.deepEqual(adjacency.out[key('s', 'x')], [
      { key: key('t', 'a'), edgeId: 'e1' },
      { key: key('t', 'b'), edgeId: 'e2' }
    ]);
    assert.deepEqual(adjacency.inn[key('t', 'a')], [
      { key: key('s', 'x'), edgeId: 'e1' },
      { key: key('s', 'y'), edgeId: 'e3' }
    ]);
    assert.equal(adjacency.out[key('t', 'a')], undefined);
  });
});

describe('computeCone', () => {
  const edges = [
    edge('e1', 'A', 'a', 'B', 'b'),
    edge('e2', 'B', 'b', 'C', 'c'),
    // joins two cone members but bypasses the anchor
    edge('e3', 'A', 'a', 'C', 'c'),
    // another parent of C, unrelated to B
    edge('e4', 'X', 'x', 'C', 'c'),
    // a different column of B
    edge('e5', 'B', 'other', 'C', 'c2')
  ];

  test('collects the upstream and downstream columns of the anchor', () => {
    const cone = lf.computeCone(lf.buildAdjacency(edges), { nodeId: 'B', handleId: 'b' });
    assert.deepEqual(
      Object.keys(cone.columnKeys).sort(),
      [key('A', 'a'), key('B', 'b'), key('C', 'c')].sort()
    );
    assert.deepEqual(Object.keys(cone.nodeIds).sort(), ['A', 'B', 'C']);
  });

  test('only traversed edges join the cone', () => {
    const cone = lf.computeCone(lf.buildAdjacency(edges), { nodeId: 'B', handleId: 'b' });
    assert.deepEqual(Object.keys(cone.edgeIds).sort(), ['e1', 'e2']);
  });

  test('walks more than one hop each way', () => {
    const chain = [
      edge('e1', 'A', 'a', 'B', 'b'),
      edge('e2', 'B', 'b', 'C', 'c'),
      edge('e3', 'C', 'c', 'D', 'd'),
      edge('e4', 'D', 'd', 'E', 'e')
    ];
    const cone = lf.computeCone(lf.buildAdjacency(chain), { nodeId: 'C', handleId: 'c' });
    assert.deepEqual(Object.keys(cone.nodeIds).sort(), ['A', 'B', 'C', 'D', 'E']);
    assert.deepEqual(Object.keys(cone.edgeIds).sort(), ['e1', 'e2', 'e3', 'e4']);
  });

  test('terminates on a cycle', () => {
    const cycle = [edge('e1', 'A', 'a', 'B', 'b'), edge('e2', 'B', 'b', 'A', 'a')];
    const cone = lf.computeCone(lf.buildAdjacency(cycle), { nodeId: 'A', handleId: 'a' });
    assert.deepEqual(Object.keys(cone.columnKeys).sort(), [key('A', 'a'), key('B', 'b')].sort());
    assert.deepEqual(Object.keys(cone.edgeIds).sort(), ['e1', 'e2']);
  });

  test('an unconnected column is a cone of one', () => {
    const cone = lf.computeCone(lf.buildAdjacency(edges), { nodeId: 'Z', handleId: 'z' });
    assert.deepEqual(Object.keys(cone.columnKeys), [key('Z', 'z')]);
    assert.deepEqual(cone.edgeIds, {});
    assert.deepEqual({ ...cone.nodeIds }, { Z: true });
  });
});

// A plain object already has a constructor and a toString, so a lookup by
// table name can find something that was never put there
describe('tables named like JavaScript built-ins', () => {
  const nodes = [table('constructor', 'source', ['a']), table('toString', 'target', ['a'], 400)];
  const edges = [edge('e1', 'constructor', 'a', 'toString', 'a')];

  test('fold and collect table edges only when they should', () => {
    const folds = lf.findFolds(nodes, edges, 15);
    assert.equal(folds.constructor, undefined);
    const display = lf.buildDisplay(edges, folds);
    assert.deepEqual(display.edges, edges);
    assert.equal(display.tableTargets.toString, undefined);
    assert.deepEqual(lf.buildDisplay(edges).edges, edges);
  });

  test('get a lane, and stay out of a cone that misses them', () => {
    near(lf.computeLaneFractions(nodes, edges).e1, 0.5);
    assert.equal(lf.rowOffsets(nodes, edges).toString, 0);
    const cone = lf.computeCone(lf.buildAdjacency([]), { nodeId: 'toString', handleId: 'a' });
    assert.equal(cone.nodeIds.constructor, undefined);
  });
});

describe('theming', () => {
  const lightColors = { bg: '#f0f7ff', border: '#3b82f6', header: '#1d4ed8', custom: 'kept' };

  test('light theme hands back the payload colors untouched', () => {
    const node = { data: { tableType: 'source', colors: lightColors } };
    assert.equal(lf.themeNodeColors(node, 'light'), lightColors);
    assert.deepEqual(lf.themeNodeColors({}, 'light'), {});
  });

  test('dark theme remaps known table types and keeps other keys', () => {
    const node = { data: { tableType: 'transform', colors: lightColors } };
    const before = structuredClone(lightColors);
    const colors = lf.themeNodeColors(node, 'dark');
    assert.equal(colors.bg, lf.DARK_NODE_PALETTES.transform.bg);
    assert.equal(colors.border, lf.DARK_NODE_PALETTES.transform.border);
    assert.equal(colors.header, lf.DARK_NODE_PALETTES.transform.header);
    assert.equal(colors.nodeBg, lf.THEME_COLORS.dark.nodeBg);
    assert.equal(colors.text, lf.THEME_COLORS.dark.text);
    assert.equal(colors.custom, 'kept');
    assert.deepEqual(lightColors, before);
  });

  test('dark theme leaves an unknown table type on its light colors', () => {
    const node = { data: { tableType: 'staging', colors: lightColors } };
    assert.equal(lf.themeNodeColors(node, 'dark'), lightColors);
  });

  test('darkEdgeColor swaps the two R-side grays and nothing else', () => {
    assert.equal(lf.darkEdgeColor('#64748b'), '#94a3b8');
    assert.equal(lf.darkEdgeColor('#94a3b8'), '#64748b');
    assert.equal(lf.darkEdgeColor('#ff0000'), '#ff0000');
  });

  test('themeEdge is the identity in light mode', () => {
    const e = edge('e1', 's', 'x', 't', 'a', { style: { stroke: '#64748b' } });
    assert.equal(lf.themeEdge(e, 'light'), e);
  });

  test('themeEdge recolors a copy in dark mode', () => {
    const e = edge('e1', 's', 'x', 't', 'a', {
      style: { stroke: '#64748b', strokeWidth: 2 },
      labelStyle: { fill: '#94a3b8' },
      labelBgStyle: { fill: '#ffffff' }
    });
    const before = structuredClone(e);
    const themed = lf.themeEdge(e, 'dark');
    assert.notEqual(themed, e);
    assert.deepEqual(themed.style, { stroke: '#94a3b8', strokeWidth: 2 });
    assert.deepEqual(themed.labelStyle, { fill: '#64748b' });
    assert.deepEqual(themed.labelBgStyle, { fill: '#1e1e1e' });
    assert.deepEqual(e, before);
  });

  test('themeEdge passes user styling through in dark mode', () => {
    const e = edge('e1', 's', 'x', 't', 'a', {
      style: { stroke: '#ff0000' },
      labelBgStyle: { fill: '#eeeeee' }
    });
    const themed = lf.themeEdge(e, 'dark');
    assert.equal(themed.style.stroke, '#ff0000');
    assert.equal(themed.labelBgStyle, e.labelBgStyle);
    assert.equal('style' in lf.themeEdge(edge('e2', 's', 'x', 't', 'a'), 'dark'), false);
  });
});

describe('hoverCard', () => {
  test('positions the card in container pixels with theme colors', () => {
    const t = lf.THEME_COLORS.dark;
    const card = lf.hoverCard(fakeReact, t, { left: 12, top: 34 }, 'body');
    assert.equal(card.type, 'div');
    assert.equal(card.props.style.left, '12px');
    assert.equal(card.props.style.top, '34px');
    assert.equal(card.props.style.transform, 'translateY(-50%)');
    assert.equal(card.props.style.background, t.legendBg);
    assert.equal(card.props.style.color, t.legendText);
    assert.deepEqual(card.children, ['body']);
  });

  test('flip moves the card to the left of its anchor', () => {
    const card = lf.hoverCard(fakeReact, lf.THEME_COLORS.light, { left: 0, top: 0, flip: true }, null);
    assert.equal(card.props.style.transform, 'translate(-100%, -50%)');
  });
});

describe('legendPanel', () => {
  const Panel = function Panel() {};
  const rowsOf = (panel) => panel.children[0];

  test('lists only the table types present, then the direct edge row', () => {
    const panel = lf.legendPanel(fakeReact, Panel, 'light', ['source', 'target'], false);
    assert.equal(panel.type, Panel);
    assert.equal(panel.props.position, 'top-right');
    assert.deepEqual(rowsOf(panel).map((row) => row.props.key), ['source', 'target', 'direct']);
    assert.deepEqual(rowsOf(panel).map((row) => row.children[1]), ['Source', 'Target', 'Direct']);
  });

  test('adds the indirect row only when indirect edges exist', () => {
    const panel = lf.legendPanel(fakeReact, Panel, 'light', [], true);
    assert.deepEqual(rowsOf(panel).map((row) => row.props.key), ['direct', 'indirect']);
    assert.equal(rowsOf(panel)[1].children[0].props.style.borderTop, '2px dashed #94a3b8');
  });

  test('swatches and lines follow the theme', () => {
    const light = rowsOf(lf.legendPanel(fakeReact, Panel, 'light', ['source'], true));
    assert.equal(light[0].children[0].props.style.background, '#3b82f6');
    assert.equal(light[1].children[0].props.style.borderTop, '2px solid #64748b');

    const dark = rowsOf(lf.legendPanel(fakeReact, Panel, 'dark', ['source'], true));
    assert.equal(dark[0].children[0].props.style.background, lf.DARK_NODE_PALETTES.source.border);
    assert.equal(dark[1].children[0].props.style.borderTop, '2px solid #94a3b8');
    assert.equal(dark[2].children[0].props.style.borderTop, '2px dashed #64748b');
  });
});

describe('exportPng', () => {
  // A bundle stub that records what exportPng asks of it
  function fakeBundle(rawBounds, toPngResult) {
    const calls = { toPng: [], viewport: [] };
    return {
      calls,
      getNodesBounds: () => rawBounds,
      getViewportForBounds: (...args) => {
        calls.viewport.push(args);
        return { x: 5, y: 6, zoom: 2 };
      },
      toPng: (el, options) => {
        calls.toPng.push({ el, options });
        return toPngResult || Promise.resolve('data:image/png;base64,AAAA');
      }
    };
  }

  function fakeDocument() {
    const link = { clicked: 0, removed: 0, click() { this.clicked++; }, remove() { this.removed++; } };
    const appended = [];
    return {
      link,
      appended,
      createElement: () => link,
      body: { appendChild: (node) => appended.push(node) }
    };
  }

  const viewportEl = { id: 'viewport' };
  const el = { querySelector: (sel) => (sel === '.react-flow__viewport' ? viewportEl : null) };
  const flowWith = (nodes) => ({ getNodes: () => nodes });
  const flush = () => new Promise((resolve) => setImmediate(resolve));

  test('renders the node bounds at 2x and downloads the result', async () => {
    const bundle = fakeBundle({ x: 0, y: 0, width: 952, height: 452 });
    const doc = fakeDocument();
    await withGlobals({ window: { ReactFlowBundle: bundle }, document: doc }, async () => {
      lf.exportPng(el, { flow: flowWith([{ id: 'n' }]) }, 'light');
      await flush();
    });

    // The zero padding argument is required; omitting it yields NaNs
    assert.deepEqual(bundle.calls.viewport, [[
      { x: -24, y: -24, width: 1000, height: 500 }, 2000, 1000, 2, 2, 0
    ]]);
    const call = bundle.calls.toPng[0];
    assert.equal(call.el, viewportEl);
    assert.equal(call.options.width, 2000);
    assert.equal(call.options.height, 1000);
    assert.equal(call.options.backgroundColor, lf.THEME_COLORS.light.exportBg);
    assert.equal(call.options.style.transform, 'translate(5px, 6px) scale(2)');

    assert.equal(doc.link.download, 'lineage.png');
    assert.equal(doc.link.href, 'data:image/png;base64,AAAA');
    assert.deepEqual(doc.appended, [doc.link]);
    assert.equal(doc.link.clicked, 1);
    assert.equal(doc.link.removed, 1);
  });

  test('caps giant graphs at 4096px a side', async () => {
    const bundle = fakeBundle({ x: 0, y: 0, width: 9952, height: 4952 });
    await withGlobals({ window: { ReactFlowBundle: bundle }, document: fakeDocument() }, async () => {
      lf.exportPng(el, { flow: flowWith([{ id: 'n' }]) }, 'dark');
      await flush();
    });
    const options = bundle.calls.toPng[0].options;
    assert.equal(options.width, 4096);
    assert.equal(options.height, 2048);
    assert.equal(options.backgroundColor, lf.THEME_COLORS.dark.exportBg);
  });

  test('does nothing without a flow, nodes, bundle support, or a viewport', async () => {
    const bundle = fakeBundle({ x: 0, y: 0, width: 100, height: 100 });
    const noToPng = Object.assign(fakeBundle({}), { toPng: undefined });
    await withGlobals({ window: { ReactFlowBundle: bundle }, document: fakeDocument() }, async () => {
      lf.exportPng(el, { flow: null }, 'light');
      lf.exportPng(el, { flow: flowWith([]) }, 'light');
      lf.exportPng({ querySelector: () => null }, { flow: flowWith([{ id: 'n' }]) }, 'light');
    });
    await withGlobals({ window: { ReactFlowBundle: noToPng }, document: fakeDocument() }, async () => {
      lf.exportPng(el, { flow: flowWith([{ id: 'n' }]) }, 'light');
    });
    assert.equal(bundle.calls.toPng.length, 0);
  });

  test('logs a failed export instead of throwing', async () => {
    const bundle = fakeBundle({ x: 0, y: 0, width: 100, height: 100 }, Promise.reject(new Error('boom')));
    const logged = [];
    const fakeConsole = Object.assign({}, console, { error: (...args) => logged.push(args) });
    await withGlobals(
      { window: { ReactFlowBundle: bundle }, document: fakeDocument(), console: fakeConsole },
      async () => {
        lf.exportPng(el, { flow: flowWith([{ id: 'n' }]) }, 'light');
        await flush();
      }
    );
    assert.equal(logged.length, 1);
    assert.equal(logged[0][1].message, 'boom');
  });
});

describe('watchContainerSize', () => {
  // Captures the observer callback and queues animation frames so a test
  // can fire them by hand
  function browser() {
    const b = { observers: [], frames: [], cancelled: [] };
    b.globals = {
      ResizeObserver: class {
        constructor(callback) { this.callback = callback; this.observed = []; b.observers.push(this); }
        observe(target) { this.observed.push(target); }
        disconnect() { this.disconnected = true; }
      },
      requestAnimationFrame: (callback) => { b.frames.push(callback); return b.frames.length; },
      cancelAnimationFrame: (id) => { b.cancelled.push(id); }
    };
    b.fire = () => b.observers[0].callback();
    return b;
  }

  function flowWith(nodes) {
    const flow = { fits: [], getNodes: () => nodes, fitView: (options) => flow.fits.push(options) };
    return flow;
  }

  const measuredNode = { measured: { width: 200, height: 77 } };

  test('does nothing where ResizeObserver is missing', () => {
    const state = { flow: null, fitObserver: null, fitRaf: null };
    lf.watchContainerSize({ offsetWidth: 800, offsetHeight: 600 }, state);
    assert.equal(state.fitObserver, null);
  });

  test('re-fits when the container size changes, not when it repeats', async () => {
    const b = browser();
    const el = { offsetWidth: 800, offsetHeight: 600 };
    const state = { flow: flowWith([measuredNode]), fitObserver: null, fitRaf: null };
    await withGlobals(b.globals, () => {
      lf.watchContainerSize(el, state);
      assert.deepEqual(state.fitObserver.observed, [el]);
      b.fire();
      b.fire();
      assert.deepEqual(state.flow.fits, [lf.FIT_VIEW_OPTIONS]);
      el.offsetWidth = 1000;
      b.fire();
      assert.equal(state.flow.fits.length, 2);
    });
  });

  test('ignores a collapsed container', async () => {
    const b = browser();
    const state = { flow: flowWith([measuredNode]), fitObserver: null, fitRaf: null };
    await withGlobals(b.globals, () => {
      lf.watchContainerSize({ offsetWidth: 0, offsetHeight: 600 }, state);
      b.fire();
      assert.equal(state.flow.fits.length, 0);
      assert.equal(b.frames.length, 0);
    });
  });

  test('waits on animation frames until the nodes are measured', async () => {
    const b = browser();
    const nodes = [{ measured: null }];
    const state = { flow: flowWith(nodes), fitObserver: null, fitRaf: null };
    await withGlobals(b.globals, () => {
      lf.watchContainerSize({ offsetWidth: 800, offsetHeight: 600 }, state);
      b.fire();
      assert.equal(state.flow.fits.length, 0);
      assert.equal(state.fitRaf, 1);

      nodes[0] = measuredNode;
      b.frames.shift()();
      assert.equal(state.flow.fits.length, 1);
      assert.equal(state.fitRaf, null);
    });
  });

  test('gives up after 60 frames without measurements', async () => {
    const b = browser();
    const state = { flow: flowWith([]), fitObserver: null, fitRaf: null };
    await withGlobals(b.globals, () => {
      lf.watchContainerSize({ offsetWidth: 800, offsetHeight: 600 }, state);
      b.fire();
      let ran = 0;
      while (b.frames.length > 0) {
        b.frames.shift()();
        ran++;
      }
      assert.equal(ran, 60);
      assert.equal(state.flow.fits.length, 0);
    });
  });

  test('a new resize cancels the pending retry', async () => {
    const b = browser();
    const state = { flow: flowWith([]), fitObserver: null, fitRaf: null };
    await withGlobals(b.globals, () => {
      lf.watchContainerSize({ offsetWidth: 800, offsetHeight: 600 }, state);
      b.fire();
      b.fire();
      assert.deepEqual(b.cancelled, [1]);
    });
  });
});

describe('SVG helpers', () => {
  test('escapeHtml covers the characters that matter inside markup and attributes', () => {
    assert.equal(
      lf.escapeHtml('<a href="x">&</a>'),
      '&lt;a href=&quot;x&quot;&gt;&amp;&lt;/a&gt;'
    );
    assert.equal(lf.escapeHtml(2), '2');
  });

  test('columnsOf always returns an array', () => {
    assert.deepEqual(lf.columnsOf({ data: { columns: ['a', 'b'] } }), ['a', 'b']);
    assert.deepEqual(lf.columnsOf({ data: { columns: 'a' } }), ['a']);
    assert.deepEqual(lf.columnsOf({}), []);
    // create_table_node() takes numbers, and handle ids in the DOM are text
    assert.deepEqual(lf.columnsOf({ data: { columns: [2020, 2021] } }), ['2020', '2021']);
  });

  test('node height is the header plus one row per column', () => {
    assert.equal(lf.svgNodeHeight({ data: { columns: ['a', 'b'] } }), lf.SVG_HEADER_H + 2 * lf.SVG_ROW_H);
    assert.equal(lf.svgNodeHeight({}), lf.SVG_HEADER_H);
  });

  test('edges anchor at the row center, or the header for an unknown handle', () => {
    const node = { position: { x: 0, y: 100 }, data: { columns: ['a', 'b'] } };
    assert.equal(lf.svgAnchorY(node, 'b'), 100 + lf.SVG_HEADER_H + lf.SVG_ROW_H + lf.SVG_ROW_H / 2);
    assert.equal(lf.svgAnchorY(node, 'zz'), 100 + lf.SVG_HEADER_H / 2);
    // A column named by a number, which R sends as one on both ends
    const years = { position: node.position, data: { columns: [2020, 2021] } };
    assert.equal(lf.svgAnchorY(years, 2021), lf.svgAnchorY(node, 'b'));
  });

  test('svgTruncate trims to the limit with an ellipsis', () => {
    assert.equal(lf.svgTruncate('short', 10), 'short');
    assert.equal(lf.svgTruncate('exactly-10', 10), 'exactly-10');
    const cut = lf.svgTruncate('abcdefghijklmnop', 10);
    assert.equal(cut, 'abcdefghi…');
    assert.equal(cut.length, 10);
    assert.equal(lf.svgTruncate(12345, 3), '12…');
  });
});

describe('renderSVG', () => {
  function render(x, elProps, height) {
    const el = Object.assign({ offsetHeight: 0, innerHTML: '' }, elProps);
    lf.renderSVG(el, x, 800, height);
    return el.innerHTML;
  }

  const source = {
    id: 'orders',
    position: { x: 0, y: 0 },
    data: { label: 'orders', columns: ['id', 'amount'], tableType: 'source',
            colors: { bg: '#f0f7ff', border: '#3b82f6', header: '#1d4ed8' } }
  };
  const target = {
    id: 'summary',
    position: { x: 250, y: 0 },
    data: { label: 'summary', columns: ['total'], tableType: 'target',
            colors: { bg: '#f0fdf4', border: '#10b981', header: '#059669' } }
  };

  test('an empty graph draws a default frame', () => {
    const html = render({});
    assert.ok(html.startsWith('<svg '));
    assert.ok(html.includes('viewBox="-20 -20 840 240"'));
    assert.ok(html.includes('<defs></defs>'));
    assert.ok(html.includes('Tables: 0 | Edges: 0'));
  });

  test('the frame hugs the nodes with 20px of padding', () => {
    const html = render({ nodes: [source, target] });
    // widest extent: target x (250) + node width; tallest: source, two rows
    const w = 250 + lf.SVG_NODE_W + 40;
    const h = lf.SVG_HEADER_H + 2 * lf.SVG_ROW_H + 40;
    assert.ok(html.includes('viewBox="-20 -20 ' + w + ' ' + h + '"'));
    assert.ok(html.includes('Tables: 2 | Edges: 0'));
  });

  test('height comes from the element, then the argument, with a 200px floor', () => {
    assert.ok(render({}, { offsetHeight: 644 }).includes('height="600"'));
    assert.ok(render({}, {}, 500).includes('height="456"'));
    assert.ok(render({}, {}).includes('height="356"'));
    assert.ok(render({}, { offsetHeight: 100 }).includes('height="200"'));
  });

  test('an edge runs from the source row to just short of the target row', () => {
    const html = render({
      nodes: [source, target],
      edges: [edge('e1', 'orders', 'amount', 'summary', 'total')]
    });
    // amount is row 1 of orders, total is row 0 of summary; a short span
    // falls back to the 40px minimum control-point offset
    const y1 = lf.SVG_HEADER_H + lf.SVG_ROW_H + lf.SVG_ROW_H / 2;
    const y2 = lf.SVG_HEADER_H + lf.SVG_ROW_H / 2;
    assert.ok(html.includes(
      '<path d="M 200 ' + y1 + ' C 240 ' + y1 + ', 204 ' + y2 + ', 244 ' + y2 + '"'
    ));
    assert.ok(html.includes('stroke="#64748b" stroke-width="2"'));
    assert.ok(html.includes('marker-end="url(#lineage-arrow-64748b)"'));
  });

  test('a long span scales the control points to 40% of the distance', () => {
    const far = Object.assign({}, target, { position: { x: 1006, y: 0 } });
    const html = render({
      nodes: [source, far],
      edges: [edge('e1', 'orders', 'id', 'summary', 'total')]
    });
    const d = html.split('<path d="')[1].split('"')[0];
    const numbers = d.split(/[ ,MC]+/).filter(Boolean).map(Number);
    // M x1 y1 C c1x c1y, c2x c2y, x2 y2 with x1 = 200 and x2 = 1000
    near(numbers[2], 200 + 320);
    near(numbers[4], 1000 - 320);
  });

  test('one arrowhead marker per distinct edge color', () => {
    const html = render({
      nodes: [source, target],
      edges: [
        edge('e1', 'orders', 'id', 'summary', 'total'),
        edge('e2', 'orders', 'amount', 'summary', 'total'),
        edge('e3', 'orders', 'amount', 'summary', 'total', {
          style: { stroke: '#94a3b8', strokeDasharray: '5 5', strokeWidth: 1 }
        })
      ]
    });
    assert.equal(html.split('<marker ').length - 1, 2);
    assert.ok(html.includes('stroke-dasharray="5 5"'));
    assert.ok(html.includes('stroke="#94a3b8" stroke-width="1"'));
  });

  test('an edge with a missing endpoint is skipped but still counted', () => {
    const html = render({
      nodes: [source],
      edges: [edge('e1', 'orders', 'id', 'nowhere', 'x')]
    });
    assert.equal(html.includes('<path '), false);
    assert.ok(html.includes('Tables: 1 | Edges: 1'));
  });

  test('an indirect source draws one dashed edge into the header, and every edge is counted', () => {
    const dashed = { style: { strokeDasharray: '6 4' }, data: { transformation: 'filter' } };
    const wide = Object.assign({}, target, {
      data: Object.assign({}, target.data, { columns: ['total', 'n'] })
    });
    const html = render({
      nodes: [source, wide],
      edges: [
        edge('e1', 'orders', 'id', 'summary', 'total', dashed),
        edge('e2', 'orders', 'id', 'summary', 'n', dashed)
      ]
    });
    assert.equal(html.split('<path ').length - 1, 1);
    assert.ok(html.includes(', 244 ' + lf.SVG_HEADER_H / 2 + '"'));
    assert.ok(html.includes('Tables: 2 | Edges: 2'));
  });

  test('a long table is drawn folded, with the hidden names in a tooltip', () => {
    const columns = ['a', '<b>', 'c'];
    const x = {
      nodes: [table('s', 'source', columns), table('t', 'target', columns.concat('n'), 400)],
      edges: columns.map((col) => lineageEdge('s', col, 't', col, 'identity', col)),
      options: { foldOver: 3 }
    };
    // Only t has more than three columns
    const html = render(x);
    assert.ok(html.includes('<title>a, &lt;b&gt;, c</title>'));
    assert.ok(html.includes('>3 unchanged</text>'));
    assert.equal(html.split('>a</text>').length - 1, 1);
    assert.ok(html.includes('>n</text>'));
    // The three edges leave their own rows and meet at the fold row
    const foldY = html.match(/<text x="414" y="([-0-9.]+)"[^>]*>3 unchanged/)[1];
    assert.equal(html.split(', 394 ' + foldY + '"').length - 1, 3);
    assert.ok(html.includes('Tables: 2 | Edges: 3'));

    const open = render(Object.assign({}, x, { options: {} }));
    assert.equal(open.includes('unchanged'), false);
    assert.equal(open.split('>a</text>').length - 1, 2);
  });

  test('labels, columns, and tooltips are escaped before reaching innerHTML', () => {
    const hostile = {
      id: 'n',
      position: { x: 0, y: 0 },
      data: {
        label: '<script>x</script>',
        columns: ['"><img src=x>'],
        columnTypes: { '"><img src=x>': '<i>int</i>' },
        columnLabels: { '"><img src=x>': 'A & B' }
      }
    };
    const html = render({ nodes: [hostile] });
    assert.equal(html.includes('<script'), false);
    assert.equal(html.includes('<img'), false);
    assert.equal(html.includes('<i>'), false);
    assert.ok(html.includes('&lt;script&gt;x&lt;/script&gt;'));
    assert.ok(html.includes(
      '<title>&quot;&gt;&lt;img src=x&gt; — &lt;i&gt;int&lt;/i&gt;\nA &amp; B</title>'
    ));
  });

  test('rows without metadata get no tooltip', () => {
    assert.equal(render({ nodes: [source] }).includes('<title>'), false);
  });

  test('a node without colors or a label falls back to source blue and its id', () => {
    const bare = { id: 'a_table_name_well_beyond_the_limit', position: { x: 0, y: 0 } };
    const html = render({ nodes: [bare] });
    assert.ok(html.includes('fill="#f0f7ff"'));
    assert.ok(html.includes('>a_table_name_well_bey…</text>'));
  });

  test('dark theme swaps the canvas, the default edge gray, and node palettes', () => {
    const html = render({
      nodes: [source, target],
      edges: [edge('e1', 'orders', 'id', 'summary', 'total')],
      options: { theme: 'dark' }
    });
    assert.ok(html.includes('background: #141414'));
    assert.ok(html.includes('marker-end="url(#lineage-arrow-94a3b8)"'));
    assert.ok(html.includes('fill="' + lf.DARK_NODE_PALETTES.source.bg + '"'));
    assert.ok(html.includes('fill="' + lf.THEME_COLORS.dark.text + '"'));
  });

  test('theme "auto" resolves once from prefers-color-scheme', async () => {
    const prefersDark = { matchMedia: () => ({ matches: true }) };
    const prefersLight = { matchMedia: () => ({ matches: false }) };
    await withGlobals({ window: prefersDark }, () => {
      assert.ok(render({ options: { theme: 'auto' } }).includes('background: #141414'));
    });
    await withGlobals({ window: prefersLight }, () => {
      assert.ok(render({ options: { theme: 'auto' } }).includes('background: #fafafa'));
    });
    await withGlobals({ window: {} }, () => {
      assert.ok(render({ options: { theme: 'auto' } }).includes('background: #fafafa'));
    });
  });
});

describe('widget binding', () => {
  const payload = {
    nodes: [{ id: 'n', position: { x: 0, y: 0 }, data: { label: 'n', columns: ['a'] } }],
    edges: []
  };

  test('registers as the lineage_flow output widget', () => {
    assert.equal(widgetDef.name, 'lineage_flow');
    assert.equal(widgetDef.type, 'output');
  });

  test('falls back to the static SVG when the React Flow bundle is absent', async () => {
    const el = { offsetWidth: 800, offsetHeight: 600, innerHTML: '' };
    await withGlobals({ window: {} }, () => {
      const instance = widgetDef.factory(el, 800, 600);
      instance.renderValue(payload);
      instance.resize(400, 300);
    });
    assert.ok(el.innerHTML.includes('Column lineage (static SVG) | Tables: 1'));
  });

  test('a hidden container defers the first render until it has a size', async () => {
    const observers = [];
    class FakeResizeObserver {
      constructor(callback) { this.callback = callback; this.observed = []; observers.push(this); }
      observe(target) { this.observed.push(target); }
      disconnect() { this.disconnected = true; }
    }
    const el = { offsetWidth: 0, offsetHeight: 0, innerHTML: '' };
    await withGlobals({ window: {}, ResizeObserver: FakeResizeObserver }, () => {
      const instance = widgetDef.factory(el, 800, 600);
      instance.renderValue(payload);
      assert.equal(el.innerHTML, '');
      assert.deepEqual(observers[0].observed, [el]);

      // still hidden: keep waiting
      observers[0].callback();
      assert.equal(el.innerHTML, '');

      // a re-render while waiting replaces the pending observer
      instance.renderValue(payload);
      assert.equal(observers[0].disconnected, true);
      assert.equal(observers.length, 2);

      el.offsetWidth = 800;
      el.offsetHeight = 600;
      observers[1].callback();
      assert.ok(el.innerHTML.includes('<svg '));
      assert.equal(observers[1].disconnected, true);
    });
  });
});
