import React from 'react';
import ReactDOM from 'react-dom';
import {
  ReactFlow,
  Background,
  Controls,
  ControlButton,
  MiniMap,
  Panel,
  Handle,
  Position,
  applyNodeChanges,
  applyEdgeChanges,
  addEdge,
  BaseEdge,
  EdgeLabelRenderer,
  getSmoothStepPath,
  getNodesBounds,
  getViewportForBounds
} from '@xyflow/react';
import { toPng } from 'html-to-image';
import '@xyflow/react/dist/style.css';

// Custom Table Node Component for column-level lineage
const TableNode = ({ data, isConnectable, id }) => {
  // Ensure columns is always an array (handle R's single-element vectors)
  const columns = Array.isArray(data.columns)
    ? data.columns
    : (data.columns ? [data.columns] : []);
  const colors = data.colors || { bg: '#f0f7ff', border: '#3b82f6', header: '#1d4ed8' };
  const nodeBg = colors.nodeBg || 'white';
  const textColor = colors.text || '#1f2937';
  const rowBorder = colors.rowBorder || '#e5e7eb';
  const hoverBg = colors.hoverBg || '#ffffff';
  const selectedBg = colors.selectedBg || '#fef3c7';

  // Get the hover/click callbacks from data if available
  const onColumnHover = data.onColumnHover || (() => {});
  const onColumnClick = data.onColumnClick || null;
  // Trace-cone state injected by the widget binding: dimmed marks a node
  // entirely outside the traced cone, dimmedColumns the rows outside it
  // on a node partially inside, selectedColumn the traced anchor
  const dimmedColumns = data.dimmedColumns || [];
  const selectedColumn = data.selectedColumn || null;
  // Handle id on the header, set when an edge points at the whole table
  const tableHandle = data.tableHandle || null;
  // The row standing in for the unchanged columns of a long table: its
  // handle id, label, open/dimmed/selected state, and what a click does
  const fold = data.fold || null;

  const handle = (type, handleId) => (
    <Handle
      type={type}
      position={type === 'target' ? Position.Left : Position.Right}
      id={handleId}
      style={{
        background: colors.border,
        width: '10px',
        height: '10px',
        border: `2px solid ${nodeBg}`,
        [type === 'target' ? 'left' : 'right']: '-6px'
      }}
      isConnectable={isConnectable}
    />
  );

  // Look and behavior shared by the column rows and the fold row
  const rowProps = ({ handleId, isSelected, isDimmed, isLast, onClick }) => ({
    style: {
      padding: '8px 14px',
      borderBottom: isLast ? 'none' : `1px solid ${rowBorder}`,
      display: 'flex',
      alignItems: 'center',
      position: 'relative',
      transition: 'background 0.15s ease',
      background: isSelected ? selectedBg : 'transparent',
      opacity: isDimmed ? 0.35 : 1,
      cursor: onClick ? 'pointer' : 'default'
    },
    onMouseEnter: (e) => {
      if (isDimmed) return;
      if (!isSelected) {
        e.currentTarget.style.background = hoverBg;
      }
      onColumnHover(id, handleId);
    },
    onMouseLeave: (e) => {
      e.currentTarget.style.background = isSelected ? selectedBg : 'transparent';
      onColumnHover(null, null);
    },
    onClick: (e) => {
      if (onClick) {
        // Keep row clicks out of React Flow's node-selection state
        e.stopPropagation();
        onClick();
      }
    }
  });

  const labelStyle = (isSelected) => ({
    display: 'flex',
    alignItems: 'center',
    gap: '6px',
    color: textColor,
    fontWeight: isSelected ? 600 : 500
  });

  return (
    <div style={{
      background: nodeBg,
      border: `2px solid ${colors.border}`,
      borderRadius: '8px',
      minWidth: '200px',
      fontSize: '13px',
      fontFamily: '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif',
      boxShadow: '0 4px 6px -1px rgba(0, 0, 0, 0.1), 0 2px 4px -1px rgba(0, 0, 0, 0.06)',
      opacity: data.dimmed ? 0.3 : 1,
      transition: 'opacity 0.2s ease'
    }}>
      {/* Table Header */}
      <div style={{
        background: colors.header,
        color: 'white',
        padding: '10px 14px',
        fontWeight: 600,
        fontSize: '14px',
        borderTopLeftRadius: '6px',
        borderTopRightRadius: '6px',
        letterSpacing: '0.01em',
        position: 'relative'
      }}>
        {tableHandle ? handle('target', tableHandle) : null}
        {data.label}
      </div>

      {/* Column List */}
      <div style={{ background: colors.bg }}>
        {fold ? (
          <div
            {...rowProps({
              handleId: fold.handle,
              isSelected: fold.selected,
              isDimmed: fold.dimmed,
              isLast: columns.length === 0,
              onClick: fold.onToggle
            })}
            // Names inside a closed fold are not on the page, so the row
            // has to open from the keyboard too
            role="button"
            tabIndex={0}
            aria-expanded={fold.open}
            onKeyDown={(e) => {
              if (e.key === 'Enter' || e.key === ' ') {
                e.preventDefault();
                e.stopPropagation();
                if (!e.repeat) {
                  fold.onToggle();
                }
              }
            }}
          >
            {/* An open fold has nothing left to connect */}
            {fold.open ? null : handle('target', fold.handle)}
            <span style={{ ...labelStyle(fold.selected), opacity: 0.8 }}>
              <svg width="12" height="12" viewBox="0 0 12 12" fill="none">
                <path
                  d={fold.open ? 'M2.5 4.5L6 8l3.5-3.5' : 'M4.5 2.5L8 6l-3.5 3.5'}
                  stroke={colors.border} strokeWidth="1.8"
                  strokeLinecap="round" strokeLinejoin="round"
                />
              </svg>
              {fold.label}
            </span>
            {fold.open ? null : handle('source', fold.handle)}
          </div>
        ) : null}
        {columns.map((column, index) => {
          const isSelected = selectedColumn === column;
          return (
            <div
              key={column}
              {...rowProps({
                handleId: column,
                isSelected,
                isDimmed: dimmedColumns.indexOf(column) !== -1,
                isLast: index === columns.length - 1,
                onClick: onColumnClick ? () => onColumnClick(id, column) : null
              })}
            >
              {handle('target', column)}
              {/* Column name with icon */}
              <span style={labelStyle(isSelected)}>
                <svg width="12" height="12" viewBox="0 0 12 12" fill="none">
                  <rect x="1" y="1" width="10" height="10" rx="2" stroke={colors.border} strokeWidth="1.5"/>
                  <path d="M4 4h4M4 6h4M4 8h2" stroke={colors.border} strokeWidth="1.5" strokeLinecap="round"/>
                </svg>
                {column}
              </span>
              {handle('source', column)}
            </div>
          );
        })}
      </div>
    </div>
  );
};

// Right-aligned to the target handle, and lifted clear of the horizontal
// run-in so the edge reads as the label's underline rather than being
// erased by a background box.
const LABEL_GAP = 14;
const LABEL_RISE = 10;

// SVG counts dashes from the start of a path. Dashed edges that meet at one
// handle share their last stretch, where patterns counted from different
// sources fill each other's gaps and look solid. This offset makes the
// pattern end on a full dash at the target instead, so they coincide.
const ruler = document.createElementNS('http://www.w3.org/2000/svg', 'path');
const dashOffsetFromTarget = (path, dasharray) => {
  const dashes = String(dasharray).split(/[ ,]+/).map(parseFloat);
  // Twice the sum, because SVG repeats an odd-length pattern to even it out
  const period = 2 * dashes.reduce((sum, length) => sum + length, 0);
  ruler.setAttribute('d', path);
  return (period - ((ruler.getTotalLength() - dashes[0]) % period)) || 0;
};

// Smoothstep edge with a per-edge vertical "lane": data.laneFraction (0-1,
// default 0.5) sets where between source and target the vertical segment
// sits, so parallel edges don't draw on top of each other. The fraction is
// relative to the live handle positions, so lanes survive node dragging.
//
// The label is anchored to the target row rather than to the path midpoint
// getSmoothStepPath() returns. R leaves one label per target column, rows
// are 33px apart and nodes are stacked with a 60px gap, so anchoring this
// way makes label collisions impossible instead of merely unlikely.
const LineageEdge = (props) => {
  const laneFraction =
    props.data && typeof props.data.laneFraction === 'number'
      ? props.data.laneFraction
      : 0.5;
  const [path] = getSmoothStepPath({
    sourceX: props.sourceX,
    sourceY: props.sourceY,
    sourcePosition: props.sourcePosition,
    targetX: props.targetX,
    targetY: props.targetY,
    targetPosition: props.targetPosition,
    borderRadius: 5,
    stepPosition: laneFraction
  });

  // Not on an animated edge, whose dashes move from an offset of 10 to its own
  const style = props.style && props.style.strokeDasharray && !props.animated
    ? {
        ...props.style,
        strokeDashoffset: dashOffsetFromTarget(path, props.style.strokeDasharray)
      }
    : props.style;

  const labelStyle = props.labelStyle || {};
  // Canvas color, supplied per theme by the widget binding: labels knock
  // out the lines they cross instead of disappearing under them
  const halo = (props.data && props.data.labelHalo) || '#ffffff';
  const shadow = [1, 1, 2, 2, 3]
    .map((r) => `0 0 ${r}px ${halo}`)
    .join(', ');

  return (
    <>
      <BaseEdge
        id={props.id}
        path={path}
        style={style}
        markerEnd={props.markerEnd}
      />
      {props.label ? (
        // Portaled into React Flow's label layer, which paints above every
        // edge, so a label is never drawn under a neighbouring line
        <EdgeLabelRenderer>
          <div
            className="nodrag nopan"
            style={{
              position: 'absolute',
              transform:
                `translate(-100%, -50%) translate(` +
                `${props.targetX - LABEL_GAP}px, ` +
                `${props.targetY - LABEL_RISE}px)`,
              pointerEvents: 'none',
              whiteSpace: 'nowrap',
              fontFamily:
                '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif',
              fontSize: labelStyle.fontSize || 11,
              fontWeight: labelStyle.fontWeight || 500,
              color: labelStyle.fill || '#64748b',
              opacity: labelStyle.opacity,
              textShadow: shadow
            }}
          >
            {props.label}
          </div>
        </EdgeLabelRenderer>
      ) : null}
    </>
  );
};

// Export everything that the R htmlwidget will need
export {
  React,
  ReactDOM,
  ReactFlow,
  Background,
  Controls,
  ControlButton,
  MiniMap,
  Panel,
  Handle,
  Position,
  applyNodeChanges,
  applyEdgeChanges,
  addEdge,
  TableNode,
  LineageEdge,
  getNodesBounds,
  getViewportForBounds,
  toPng
};

// Also make available on window for htmlwidgets
if (typeof window !== 'undefined') {
  window.ReactFlowBundle = {
    React,
    ReactDOM,
    ReactFlow,
    Background,
    Controls,
    ControlButton,
    MiniMap,
    Panel,
    Handle,
    Position,
    applyNodeChanges,
    applyEdgeChanges,
    addEdge,
    TableNode,
    LineageEdge,
    getNodesBounds,
    getViewportForBounds,
    toPng
  };
}
