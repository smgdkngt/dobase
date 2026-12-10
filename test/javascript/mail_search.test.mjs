import assert from "node:assert/strict"
import test from "node:test"
import { hasOperator, insertOperator, toggleOperator } from "services/mail_search"

test("hasOperator detects boolean and value operators outside quotes", () => {
  assert.equal(hasOperator("from:stripe has:attachment invoice", "from:"), true)
  assert.equal(hasOperator("from:stripe has:attachment invoice", "has:attachment"), true)
  assert.equal(hasOperator("from:stripe has:attachment invoice", "is:unread"), false)
  assert.equal(hasOperator("from:", "from:"), false)
  assert.equal(hasOperator('from:"Ann Lee" invoice', "from:"), true)
  assert.equal(hasOperator('label:"Needs review" invoice', "label:"), true)
  assert.equal(hasOperator("label:", "label:"), false)
  assert.equal(hasOperator('"has:attachment"', "has:attachment"), false)
  assert.equal(hasOperator("IS:STARRED", "is:starred"), true)
})

test("toggleOperator appends and removes boolean operators cleanly", () => {
  assert.deepEqual(toggleOperator("", "has:attachment"), {
    value: "has:attachment",
    caret: 14,
    submit: true
  })

  assert.deepEqual(toggleOperator("from:stripe invoice", "has:attachment"), {
    value: "from:stripe invoice has:attachment",
    caret: 34,
    submit: true
  })

  assert.deepEqual(toggleOperator("from:stripe has:attachment invoice", "has:attachment"), {
    value: "from:stripe invoice",
    caret: 19,
    submit: true
  })

  assert.deepEqual(toggleOperator("is:unread", "is:unread"), {
    value: "",
    caret: 0,
    submit: true
  })
})

test("insertOperator inserts value prefixes and positions caret after the colon", () => {
  assert.deepEqual(insertOperator("", "from:"), {
    value: "from:",
    caret: 5,
    submit: false
  })

  assert.deepEqual(insertOperator("invoice", "from:"), {
    value: "invoice from:",
    caret: 13,
    submit: false
  })

  assert.deepEqual(insertOperator("invoice ", "before:"), {
    value: "invoice before:",
    caret: 15,
    submit: false
  })

  assert.deepEqual(insertOperator("from: invoice", "from:"), {
    value: "from: invoice",
    caret: 5,
    submit: false
  })
})
