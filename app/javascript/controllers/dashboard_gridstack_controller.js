import { Controller } from "@hotwired/stimulus";
import { GridStack, Utils } from "gridstack";
import {
  GRID_CELL_HEIGHT,
  GRID_CELL_MARGIN,
  GRID_COLUMNS,
  gridRowsForPx,
  layoutToPreferences,
  pxForGridRows,
  repackPlacement,
} from "utils/dashboard_grid_layout";

// Free-form drag / resize grid for the dashboard in customize mode on
// desktop-width viewports. The server renders each section wrapper with
// gs-x/gs-y gs-w (falling back to col_span for the width when nothing is
// saved yet); this controller hands GridStack the run-time behavior: drag from
// a card's header to move it, drag an edge/corner to resize it
// (grid-snapped), and neighbors compact around the result (engine mode
// "top" packs the grid downward rather than floating cards behind others).
//
// Below the desktop threshold (1210px) it never initializes; the CSS grid
// together with the sortable-list controller (native drop / keyboard
// reorder) and the masonry stay authoritative — the masonry is inert here
// anyway, since in customize mode the container is single-column until the
// grid takes over. Non-customize mode never mounts this controller at all.
const DESKTOP_MEDIA = "(min-width: 1210px)";

// Keyboard resize: Alt+Arrow keys resize the focused card, where Enter with
// plain arrow keys (the existing sortable-list grasp) still moves it. Alt is
// an established secondary modifier and keeps moving and resizing on one
// focus surface without an aria-mode toggle. The keydown action is bound on
// the grid container and coexists with the section's own sortable-list
// handler; a card grabbed for moving opts out via its aria-grabbed flag.
const KEYBOARD_RESIZE = {
  ArrowLeft: ["w", -1],
  ArrowRight: ["w", 1],
  ArrowUp: ["h", -1],
  ArrowDown: ["h", 1],
};

const SAVE_DEBOUNCE_MS = 300;
const KEYBOARD_RESIZE_MAX_ROWS = 24;

export default class extends Controller {
  static targets = ["item"];

  static values = { url: String };

  connect() {
    this.grid = null;
    // Debounced saves coalesce; the latest layout is sent once the previous
    // request settles (the same one-at-a-time contract as sortable-list).
    this.saveTimer = null;
    this.pendingBody = null;
    this.saveChain = null;
    this.lastSavedBody = null;
    // Base --dash-widget-h values of grow charts. Grid heights are snapped to
    // whole rows, so the chart fills the rounded cell: base values let the
    // surrounding card chrome (header, paddings) stay intact while the chart
    // height is re-derived whenever its rows change.
    this.growBases = new Map();

    this.breakpointMedia = window.matchMedia(DESKTOP_MEDIA);
    this.onMediaChange = this.onMediaChange.bind(this);
    this.breakpointMedia.addEventListener("change", this.onMediaChange);

    this.element.addEventListener("sortable:reordered", this.onReordered);
    this.element.addEventListener(
      "dashboard-widget-size:layout",
      this.onWidgetLayout,
    );

    if (this.breakpointMedia.matches) this.activate();
  }

  disconnect() {
    this.breakpointMedia?.removeEventListener("change", this.onMediaChange);
    this.element.removeEventListener("sortable:reordered", this.onReordered);
    this.element.removeEventListener(
      "dashboard-widget-size:layout",
      this.onWidgetLayout,
    );
    clearTimeout(this.saveTimer);
    const pending = this.saveNow();
    this.deactivate();
    return pending;
  }

  // ===== Activation =====

  activate() {
    if (this.grid) return;

    this.itemTargets.forEach((item) => {
      const section = item.querySelector("[data-section-key]");
      if (!section) return;

      // GridStack owns dragging: leaving the native draggable attribute on
      // would let it win mousedown and break the pointer drag.
      section.setAttribute("draggable", "false");

      const basePx = Number.parseFloat(
        section.style.getPropertyValue("--dash-widget-h") || "",
      );
      if (basePx) {
        this.growBases.set(item, { basePx, naturalPx: item.offsetHeight });
      }

      // Snap cards that GridStack will position to whole rows. Saved layouts
      // already carry a gs-h attribute; everything else is measured live.
      if (!item.hasAttribute("gs-h")) {
        item.setAttribute("gs-h", gridRowsForPx(item.offsetHeight));
      }
    });

    this.grid = new GridStack(this.element, {
      column: GRID_COLUMNS,
      cellHeight: GRID_CELL_HEIGHT,
      margin: GRID_CELL_MARGIN,
      mode: "top",
      draggable: { handle: "[data-dashboard-grid-drag-handle]" },
      resizable: { handles: "e, se" },
      alwaysShowResizeHandle: "mobile",
    });

    this.grid.on("dragstop resizestop", (event, item) => {
      this.syncGrowHeight(item);
      this.saveSoon();
    });

    // Grow charts fill their rounded cells from the start.
    this.growBases.forEach((_base, item) => this.syncGrowHeight(item));
  }

  deactivate() {
    if (!this.grid) return;

    this.grid.offAll();
    // destroy(false) keeps the element: the customize view may still be
    // live; destroy(true) would take the whole grid out of the DOM.
    this.grid.destroy(false);
    this.grid = null;

    // Undo everything GridStack wrote on the container and the items so the
    // regular single-column customize view renders as before.
    this.element.classList.remove(
      ...[...this.element.classList].filter((name) =>
        /^(grid-stack|gs-\d+)/.test(name),
      ),
    );
    this.element.style.removeProperty("height");
    this.element.removeAttribute("gs-current-row");
    this.containerVars().forEach((property) =>
      this.element.style.removeProperty(property),
    );

    this.itemTargets.forEach((item) => {
      Utils.removePositioningStyles(item);
      this.itemVars().forEach((property) =>
        item.style.removeProperty(property),
      );
      const section = item.querySelector("[data-section-key]");
      if (!section) return;
      section.setAttribute("draggable", "true");
      const base = this.growBases.get(item);
      if (base) {
        section.style.setProperty("--dash-widget-h", `${base.basePx}px`);
      }
    });
    this.growBases.clear();
  }

  // turbo:morph re-rendered the frame (hidden section added back, period
  // change): the fresh server state is the truth; rebuild the live grid.
  refresh() {
    this.deactivate();
    if (this.breakpointMedia.matches) this.activate();
  }

  onMediaChange() {
    this.breakpointMedia.matches ? this.activate() : this.deactivate();
  }

  containerVars() {
    return [
      "--gs-column-width",
      "--gs-columns",
      "--gs-cell-height",
      "--gs-item-margin-top",
      "--gs-item-margin-right",
      "--gs-item-margin-bottom",
      "--gs-item-margin-left",
    ];
  }

  itemVars() {
    return ["--gs-x", "--gs-y", "--gs-w", "--gs-h"];
  }

  // ===== Reconciliation =====

  onReordered = () => {
    if (!this.grid) return;

    const items = this.itemTargets.filter((item) => item.gridstackNode);
    const layout = items.map((item) => {
      const node = item.gridstackNode;
      return { el: item, x: node.x, y: node.y, w: node.w, h: node.h };
    });

    repackPlacement(layout).forEach((node) => {
      if (node.moved) this.grid.update(node.el, { x: node.x, y: node.y });
    });
    this.saveSoon();
  };

  // The per-widget size menu still saves its own col_span / height preference;
  // mirror its choice against the live grid so both customize surfaces agree.
  onWidgetLayout = (event) => {
    if (!this.grid) return;

    const { sectionKey, w, h } = event.detail;
    if (!sectionKey) return;
    const item = this.itemTargets.find(
      (el) =>
        el.querySelector("[data-section-key]")?.dataset.sectionKey ===
        sectionKey,
    );
    if (!item) return;

    this.grid.update(item, { ...(w ? { w } : null), ...(h ? { h } : null) });
    this.syncGrowHeight(item);
    this.saveSoon();
  };

  syncGrowHeight(item) {
    const section = item.querySelector("[data-section-key]");
    const base = this.growBases.get(item);
    const rows = item.gridstackNode?.h;
    if (!section || !base || !rows) return;

    const height = Math.round(
      base.basePx + pxForGridRows(rows) - base.naturalPx,
    );
    if (height > 0 && height !== base.basePx) {
      section.style.setProperty("--dash-widget-h", `${height}px`);
    }
  }

  // ===== Keyboard resize =====

  handleKeydown(event) {
    if (!this.grid || !event.altKey) return;

    const resize = KEYBOARD_RESIZE[event.key];
    if (!resize) return;

    const item = event.target.closest(`[data-${this.identifier}-target]`);
    if (!item || !this.element.contains(item)) return;

    const section = item.querySelector("[data-section-key]");
    // While the keyboard grasp of the sortable-list controller is active the
    // plain arrow keys move the card; Alt+arrows stay out of it.
    if (section?.getAttribute("aria-grabbed") === "true") return;

    event.preventDefault();
    const node = item.gridstackNode;
    if (!node) return;

    const [key, delta] = resize;
    const min = key === "w" ? node.minW || 1 : node.minH || 1;
    const max =
      key === "w"
        ? node.maxW || GRID_COLUMNS
        : node.maxH || KEYBOARD_RESIZE_MAX_ROWS;
    const next = Math.min(Math.max((node[key] ?? min) + delta, min), max);
    if (next === node[key]) return;

    this.grid.update(item, { [key]: next });
    this.syncGrowHeight(item);
    this.saveSoon();
  }

  // ===== Persistence =====

  saveSoon() {
    clearTimeout(this.saveTimer);
    this.saveTimer = setTimeout(() => {
      this.saveTimer = null;
      this.saveNow();
    }, SAVE_DEBOUNCE_MS);
  }

  // Sends the current layout. Saves run one at a time, and only the latest
  // layout is sent after a failed one — an older request never lands after
  // a newer one, mirroring sortable-list#sendOrder.
  saveNow() {
    const chain = this.saveChain ?? Promise.resolve();
    if (!this.grid) return chain;

    const body = this.layoutBody();
    if (body === null || body === this.lastSavedBody) return chain;

    this.pendingBody = body;
    if (!this.saveChain) {
      this.saveChain = this.flushPending().then(() => {
        this.saveChain = null;
      });
    }
    return this.saveChain;
  }

  async flushPending() {
    while (this.pendingBody != null) {
      const body = this.pendingBody;
      this.pendingBody = null;
      if (await this.sendLayout(body)) this.lastSavedBody = body;
    }
  }

  async sendLayout(body) {
    // The meta tag is missing when forgery protection is off (e.g. in tests).
    const token = document.querySelector('meta[name="csrf-token"]')?.content;
    const headers = { "Content-Type": "application/json" };
    if (token) headers["X-CSRF-Token"] = token;

    try {
      const response = await fetch(this.urlValue, {
        method: "PATCH",
        headers,
        body,
      });
      if (!response.ok) {
        console.error(
          "[Dashboard GridStack] Failed to save layout:",
          response.status,
        );
        return false;
      }
      return true;
    } catch (error) {
      console.error("[Dashboard GridStack] Failed to save layout:", error);
      return false;
    }
  }

  // Bound to turbo:before-visit: a navigation from a card link or the Done
  // button would replace the page before a debounced layout change lands,
  // dropping it otherwise.
  saveBeforeVisit(event) {
    if (this.saveTimer) clearTimeout(this.saveTimer);
    if (!this.grid) return;

    const body = this.layoutBody();
    const changed =
      this.pendingBody != null ||
      (body !== null && body !== this.lastSavedBody);
    if (!changed) return;

    event.preventDefault();
    const { url } = event.detail;
    this.saveNow().then(() => Turbo.visit(url));
  }

  layoutBody() {
    if (!this.grid) return null;

    // Map the live nodes, not grid.save(). GridStack's save() silently drops
    // w/h on nodes sitting at their own minW/minH, which lets the server-side
    // deep-merge favor a stale width from an earlier save over the live one.
    const nodes = this.grid
      .getGridItems()
      .filter((el) => el.gridstackNode)
      .map((el) => ({ ...el.gridstackNode }));

    return JSON.stringify({
      preferences: {
        dashboard_section_layout: layoutToPreferences(nodes),
      },
    });
  }
}
