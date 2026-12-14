import { describe, it } from "node:test"
import assert from "node:assert/strict"
import {
  isSheetMode,
  shouldAutoOpen,
  shouldCloseOnResize,
  sheetViewportMetrics,
  shouldRestoreFocus
} from "services/mail_notes_sheet"

describe("isSheetMode", () => {
  it("uses viewport width when outside a tile", () => {
    assert.equal(isSheetMode({ viewportWidth: 390 }), true)
    assert.equal(isSheetMode({ viewportWidth: 1023 }), true)
    assert.equal(isSheetMode({ viewportWidth: 1024 }), false)
    assert.equal(isSheetMode({ viewportWidth: 1400 }), false)
  })

  it("uses the tile width instead of the window width inside a workspace tile", () => {
    assert.equal(isSheetMode({ tileWidth: 720, viewportWidth: 1440 }), true)
    assert.equal(isSheetMode({ tileWidth: 1023, viewportWidth: 1440 }), true)
    assert.equal(isSheetMode({ tileWidth: 1100, viewportWidth: 1440 }), false)
  })
})

describe("shouldAutoOpen", () => {
  it("opens only in sheet mode when notes=open was requested and not already open or dismissed", () => {
    assert.equal(shouldAutoOpen({ wantsOpen: true, sheetMode: true, isPopoverOpen: false }), true)
    assert.equal(shouldAutoOpen({ wantsOpen: false, sheetMode: true, isPopoverOpen: false }), false)
    assert.equal(shouldAutoOpen({ wantsOpen: true, sheetMode: false, isPopoverOpen: false }), false)
    assert.equal(shouldAutoOpen({ wantsOpen: true, sheetMode: true, isPopoverOpen: true }), false)
    assert.equal(shouldAutoOpen({ wantsOpen: true, sheetMode: true, isPopoverOpen: false, dismissed: true }), false)
  })
})

describe("shouldCloseOnResize", () => {
  it("closes an open popover when the layout widens out of sheet mode", () => {
    assert.equal(shouldCloseOnResize({ sheetMode: false, isPopoverOpen: true }), true)
    assert.equal(shouldCloseOnResize({ sheetMode: true, isPopoverOpen: true }), false)
    assert.equal(shouldCloseOnResize({ sheetMode: false, isPopoverOpen: false }), false)
  })
})

describe("sheetViewportMetrics", () => {
  it("returns zero offset and null maxHeight when no virtual keyboard shrinks the viewport", () => {
    assert.deepEqual(
      sheetViewportMetrics({ layoutHeight: 844, viewportHeight: 844, viewportOffsetTop: 0 }),
      { bottom: 0, maxHeight: null }
    )
  })

  it("lifts the sheet above the keyboard and caps height to 85% of the visible viewport", () => {
    assert.deepEqual(
      sheetViewportMetrics({ layoutHeight: 844, viewportHeight: 500, viewportOffsetTop: 0 }),
      { bottom: 344, maxHeight: 425 }
    )
  })

  it("accounts for visualViewport offsetTop and enforces a minimum maxHeight", () => {
    assert.deepEqual(
      sheetViewportMetrics({ layoutHeight: 844, viewportHeight: 210, viewportOffsetTop: 20 }),
      { bottom: 614, maxHeight: 200 }
    )
  })
})

describe("shouldRestoreFocus", () => {
  it("restores focus when closed interactively from inside or via backdrop", () => {
    assert.equal(shouldRestoreFocus({ wasFocusedInside: true, activeIsBodyOrNone: false }), true)
    assert.equal(shouldRestoreFocus({ wasFocusedInside: false, activeIsBodyOrNone: true }), true)
    assert.equal(shouldRestoreFocus({ wasFocusedInside: false, activeIsBodyOrNone: false }), false)
  })

  it("does not steal focus when closed automatically on resize to desktop", () => {
    assert.equal(shouldRestoreFocus({ wasFocusedInside: true, activeIsBodyOrNone: true, closingForResize: true }), false)
  })
})
