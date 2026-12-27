// Whether the form with the keyboard is one that is being written in: from the moment a
// field in it has the keyboard until the keyboard is out of the form. What a phone's
// bottom bar goes by (layout.css): CSS sees where the keyboard is, not where it was.
const FIELD = "textarea, [contenteditable='true'], input:is(:not([type]), [type='text'], [type='search'], [type='email'], [type='url'], [type='password'], [type='number'], [type='tel'])"

/** @param {Document} document */
export function listen(document) {
  /** @type {Element | null} */
  let form = null
  const root = document.documentElement

  /** @param {EventTarget | null} target */
  const went = (target) => {
    if (!(target instanceof Element)) return

    const around = target.closest("form")
    if (target.matches(FIELD)) form = around
    else if (around !== form) form = null
    root.toggleAttribute("data-typing", Boolean(form))
  }

  document.addEventListener("focusin", ({ target }) => went(target))
  document.addEventListener("focusout", ({ relatedTarget }) => {
    if (relatedTarget) return // focusin says where to

    form = null
    root.removeAttribute("data-typing")
  })
  // A field can have had the keyboard before this was listening
  went(document.activeElement)
}
