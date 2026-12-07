import { Table, TableRow, TableHeader, TableCell } from "rhino-editor"

document.addEventListener("rhino-before-initialize", event => {
  const element = /** @type {any} */ (event.target)
  const tableClass = element?.dataset?.tableClass
  if (!tableClass || element.extensions?.some((/** @type {any} */ extension) => extension.name === "table")) return

  element.addExtensions(
    Table.configure({ resizable: false, HTMLAttributes: { class: tableClass } }),
    TableRow,
    TableHeader,
    TableCell
  )
})
