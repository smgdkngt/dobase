import { describe, it } from "node:test"
import assert from "node:assert/strict"
import { frameContentHeight, nextFrameHeight } from "services/email_frame"

describe("frameContentHeight", () => {
  it("shrinks when content becomes shorter than the iframe's previous viewport height", () => {
    // Iframe is still 800px tall from a narrower layout, but content now fits in 310px
    const height = frameContentHeight({
      rootHeight: 310,
      bodyRectHeight: 310,
      bodyScrollHeight: 310,
      innerHeight: 800,
      clientHeight: 800
    })
    assert.equal(height, 310)
  })

  it("includes body margins and borders and rounds fractional heights up", () => {
    const height = frameContentHeight({
      rootHeight: 220.2,
      bodyRectHeight: 200.4,
      bodyScrollHeight: 200,
      bodyMarginTop: 12,
      bodyMarginBottom: 16,
      bodyBorderTop: 1,
      bodyBorderBottom: 1,
      innerHeight: 300,
      clientHeight: 300
    })
    assert.equal(height, 230)
  })

  it("preserves overflowing body content such as un-cleared floats", () => {
    const height = frameContentHeight({
      rootHeight: 120,
      bodyRectHeight: 80,
      bodyScrollHeight: 260,
      bodyMarginBottom: 10,
      innerHeight: 400,
      clientHeight: 400
    })
    assert.equal(height, 270)
  })

  it("adds room for a non-overlay horizontal scrollbar without ratcheting", () => {
    const first = frameContentHeight({
      rootHeight: 250,
      bodyRectHeight: 250,
      bodyScrollHeight: 250,
      innerHeight: 250,
      clientHeight: 235
    })
    assert.equal(first, 265)

    // After applying 265px, the content is still 250px and the scrollbar is still 15px
    const second = frameContentHeight({
      rootHeight: 250,
      bodyRectHeight: 250,
      bodyScrollHeight: 250,
      innerHeight: 265,
      clientHeight: 250
    })
    assert.equal(second, 265)
    assert.equal(nextFrameHeight(first, second), null)
  })

  it("returns 0 for empty documents", () => {
    assert.equal(frameContentHeight({ rootHeight: 0, bodyRectHeight: 0, bodyScrollHeight: 0 }), 0)
    assert.equal(nextFrameHeight(null, 0), null)
  })
})

describe("nextFrameHeight", () => {
  it("returns the new height only when it differs from the current height", () => {
    assert.equal(nextFrameHeight(null, 320), 320)
    assert.equal(nextFrameHeight(320, 320), null)
    assert.equal(nextFrameHeight(320, 240), 240)
  })
})
