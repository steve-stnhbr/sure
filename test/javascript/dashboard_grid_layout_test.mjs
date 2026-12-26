import { describe, it } from "node:test"
import assert from "node:assert/strict"
import {
  gridRowsForPx,
  pxForGridRows,
  layoutToPreferences,
  repackPlacement,
} from "../../app/javascript/utils/dashboard_grid_layout.mjs"

describe("gridRowsForPx", () => {
  it("maps the height presets onto whole rows, rounding up", () => {
    assert.equal(gridRowsForPx(208), 3)
    assert.equal(gridRowsForPx(288), 4)
    assert.equal(gridRowsForPx(416), 6)
  })

  it("never drops below one row", () => {
    assert.equal(gridRowsForPx(0), 1)
  })

  it("rounds a lopsided card up to the next full row", () => {
    assert.equal(gridRowsForPx(545), 7) // 593 / 92 = 6.44 -> 7
    assert.equal(pxForGridRows(7), 596) // 7 * 92 - 2 * 24
  })
})

describe("layoutToPreferences", () => {
  it("maps grid nodes onto preferences keyed by section id", () => {
    const saved = layoutToPreferences([
      { id: "spending_trend", x: 6, y: 0, w: 6, h: 4 },
      { id: "insights_feed", x: 0, y: 0, w: 12, h: 3 },
    ])
    assert.deepEqual(saved, {
      insights_feed: { x: 0, y: 0, w: 12, h: 3 },
      spending_trend: { x: 6, y: 0, w: 6, h: 4 },
    })
  })

  it("drops nodes without an id (the drag placeholder)", () => {
    const saved = layoutToPreferences([{ id: undefined, x: 0, y: 0, w: 1, h: 1 }])
    assert.deepEqual(saved, {})
  })

  it("defaults missing coordinates instead of undefined", () => {
    const saved = layoutToPreferences([{ id: "money_flow", w: 6, h: 2 }])
    assert.deepEqual(saved, { money_flow: { x: 0, y: 0, w: 6, h: 2 } })
  })
})

describe("repackPlacement", () => {
  it("keeps DOM order as reading order left-to-right, top-to-bottom", () => {
    const placed = repackPlacement([
      { id: "a", x: 0, y: 0, w: 12, h: 2 },
      { id: "b", x: 0, y: 2, w: 6, h: 2 },
      { id: "c", x: 6, y: 2, w: 6, h: 2 },
    ])
    assert.deepEqual(
      placed.map(({ id }) => id),
      ["a", "b", "c"],
    )
    assert.deepEqual(
      placed.map(({ x, y }) => [x, y]),
      [
        [0, 0],
        [0, 2],
        [6, 2],
      ],
    )
  })

  it("swaps two half-width cards moved with the keyboard", () => {
    // c was moved above b in the DOM: c takes b's slot, b goes below.
    const [a, c, b] = repackPlacement([
      { id: "a", x: 0, y: 0, w: 12, h: 2 },
      { id: "c", x: 6, y: 2, w: 6, h: 2 },
      { id: "b", x: 0, y: 2, w: 6, h: 2 },
    ])
    assert.deepEqual(a, { ...a, x: 0, y: 0, w: 12, h: 2, moved: false })
    assert.deepEqual([c.x, c.y], [0, 2])
    assert.deepEqual([b.x, b.y], [6, 2])
    assert.equal(c.moved, true)
    assert.equal(b.moved, true)
    assert.equal(a.moved, false)
  })

  it("keeps items that already read in DOM order in place", () => {
    const [a, b] = repackPlacement([
      { id: "a", x: 0, y: 0, w: 6, h: 1 },
      { id: "b", x: 6, y: 0, w: 6, h: 1 },
    ])
    assert.deepEqual([a.x, b.x], [0, 6])
    assert.equal(a.moved, false)
    assert.equal(b.moved, false)
  })

  it("drops below other items when its column range is taken", () => {
    const [a, b] = repackPlacement([
      { id: "a", x: 0, y: 0, w: 12, h: 4 },
      { id: "b", x: 0, y: 0, w: 6, h: 1 },
    ])
    assert.deepEqual([a.x, a.y], [0, 0])
    assert.deepEqual([b.x, b.y], [0, 4])
  })
})
