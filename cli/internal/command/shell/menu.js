// Application menu template for macOS and Linux. Kept as plain data so it can
// be tested without Electron.

function buildMenuTemplate({ name, mac, actions }) {
  const act = actions || {}
  const appMenu = {
    label: name || "Dobase",
    submenu: [
      { role: "about" },
      { type: "separator" },
      { label: "Settings…", accelerator: "CmdOrCtrl+,", click: act.settings },
      { label: "Check for Updates…", click: act.checkForUpdates },
      { type: "separator" },
      { role: "services" },
      { type: "separator" },
      { role: "hide" },
      { role: "hideOthers" },
      { role: "unhide" },
      { type: "separator" },
      { role: "quit" },
    ],
  }

  const fileSubmenu = [
    { label: "New Window", accelerator: "CmdOrCtrl+N", click: act.newWindow },
    { role: "close", label: "Close Window" },
    { type: "separator" },
    { label: "Print…", accelerator: "CmdOrCtrl+P", click: act.print },
  ]
  if (!mac) {
    fileSubmenu.push(
      { type: "separator" },
      { label: "Settings…", accelerator: "CmdOrCtrl+,", click: act.settings },
      { label: "Check for Updates…", click: act.checkForUpdates },
      { type: "separator" },
      { role: "quit" },
    )
  }

  const editSubmenu = [
    { role: "undo" },
    { role: "redo" },
    { type: "separator" },
    { role: "cut" },
    { role: "copy" },
    { role: "paste" },
    ...(mac ? [{ role: "pasteAndMatchStyle" }] : []),
    { role: "delete" },
    { role: "selectAll" },
    { type: "separator" },
    { label: "Find…", accelerator: "CmdOrCtrl+F", click: act.find },
    { label: "Find Next", accelerator: "CmdOrCtrl+G", click: act.findNext },
    { label: "Find Previous", accelerator: "Shift+CmdOrCtrl+G", click: act.findPrevious },
  ]

  const viewSubmenu = [
    { label: "Back", accelerator: "CmdOrCtrl+[", click: act.back },
    { label: "Forward", accelerator: "CmdOrCtrl+]", click: act.forward },
    { type: "separator" },
    { role: "reload" },
    { role: "forceReload" },
    { type: "separator" },
    { role: "resetZoom" },
    { role: "zoomIn" },
    { role: "zoomOut" },
    { type: "separator" },
    { role: "togglefullscreen" },
  ]

  return [
    ...(mac ? [appMenu] : []),
    { label: "File", submenu: fileSubmenu },
    { label: "Edit", submenu: editSubmenu },
    { label: "View", submenu: viewSubmenu },
    { role: "windowMenu" },
  ]
}

module.exports = { buildMenuTemplate }
