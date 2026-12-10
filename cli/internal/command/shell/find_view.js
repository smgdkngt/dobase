// Runs inside find.html to drive findInPage on the parent window via IPC.
(() => {
  const input = document.getElementById("query")
  const count = document.getElementById("count")
  const prev = document.getElementById("prev")
  const next = document.getElementById("next")
  const close = document.getElementById("close")
  const api = window.dobaseFind

  if (!input || !count || !prev || !next || !close || !api) return

  function search(forward, findNext) {
    const text = input.value
    if (!text) {
      count.textContent = ""
      api.stop()
      return
    }
    api.find({ text, forward, findNext })
  }

  input.addEventListener("input", () => search(true, false))

  window.addEventListener("keydown", (event) => {
    if (event.key === "Escape") {
      event.preventDefault()
      api.close()
      return
    }
    if (event.key === "Enter" && document.activeElement === input) {
      event.preventDefault()
      search(!event.shiftKey, true)
      return
    }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "g") {
      event.preventDefault()
      search(!event.shiftKey, true)
      return
    }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "f") {
      event.preventDefault()
      input.focus()
      input.select()
    }
  })

  prev.addEventListener("click", () => search(false, true))
  next.addEventListener("click", () => search(true, true))
  close.addEventListener("click", () => api.close())

  api.onFocus((text) => {
    if (typeof text === "string" && text && !input.value) {
      input.value = text
    }
    input.focus()
    input.select()
    if (input.value) search(true, false)
  })

  api.onResult((result) => {
    if (!input.value) {
      count.textContent = ""
      return
    }
    const active = Number(result && result.active) || 0
    const matches = Number(result && result.matches) || 0
    count.textContent = `${active} / ${matches}`
  })
})()
