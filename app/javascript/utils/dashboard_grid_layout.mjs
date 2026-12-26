// Pure helpers for the customize-mode drag grid (GridStack-backed). The
// constants mirror what pages_controller passes to the server-rendered
// grid attributes, so the Ruby and JS sides stay in lockstep without
// duplicating formulas outside one file.

export const GRID_CELL_HEIGHT = 92;
export const GRID_CELL_MARGIN = 24;
export const GRID_COLUMNS = 12;

// GridStack rows for a card of `px` height. A card of h rows spans
// h * cell height minus the item margins top and bottom, so row counts
// round up past any remainder: no widget ever renders smaller than asked.
export function gridRowsForPx(px) {
  return Math.max(
    1,
    Math.ceil((px + GRID_CELL_MARGIN * 2) / GRID_CELL_HEIGHT),
  );
}

// The on-screen height a card of `rows` spans, excluding the margins.
export function pxForGridRows(rows) {
  return rows * GRID_CELL_HEIGHT - GRID_CELL_MARGIN * 2;
}

// Maps GridStack node objects (grid.save() output or live gridstackNode data)
// onto the preferences store: { sectionKey: { x, y, w, h } }.
// User#update_dashboard_preferences deep-merges each section key, so
// coexisting keys (col_span, height) are preserved. Nodes without an id
// (the drag placeholder) are dropped.
export function layoutToPreferences(nodes = []) {
  const preferences = {};
  for (const node of nodes) {
    if (node.id == null || node.id === "") continue;
    preferences[node.id] = {
      x: node.x ?? 0,
      y: node.y ?? 0,
      w: node.w,
      h: node.h,
    };
  }
  return preferences;
}

// Re-derives x/y for the grid after the DOM order of items changed (keyboard
// reorder via the sortable-list controller: Enter grabs, arrows move, release
// saves). GridStack positions items absolutely, so a DOM move alone changes
// nothing on screen. Items keep their own w and h; each is placed at the first
// free slot in reading order (left to right, then the next row), so the visual
// grid reads in exactly the order the keyboard user chose — the same DOM order
// the single-column CSS render below the 2xl breakpoint effectively shows.
export function repackPlacement(nodes = []) {
  const placed = [];

  return nodes.map((node) => {
    const { x = 0, y = 0, w = GRID_COLUMNS, h = 1 } = node;
    const occupied = (column, row) =>
      placed.some(
        (other) =>
          column < other.x + other.w &&
          column + w > other.x &&
          row < other.y + other.h &&
          row + h > other.y,
      );

    let target = null;
    for (let row = 0; target == null; row++) {
      if (row > 2000) return { ...node, moved: false };
      for (let column = 0; column <= GRID_COLUMNS - w; column++) {
        if (!occupied(column, row)) {
          target = { x: column, y: row };
          break;
        }
      }
    }

    placed.push({ x: target.x, y: target.y, w, h });
    const moved = target.x !== x || target.y !== y;
    return { ...node, x: target.x, y: target.y, moved };
  });
}
