// Preload for the frameless Find child window (find.html).
const { contextBridge, ipcRenderer } = require("electron")

contextBridge.exposeInMainWorld("dobaseFind", {
  find(options) {
    ipcRenderer.send("dobase:find", options)
  },
  stop() {
    ipcRenderer.send("dobase:find-stop")
  },
  close() {
    ipcRenderer.send("dobase:find-close")
  },
  onFocus(callback) {
    ipcRenderer.on("dobase:find-focus", (event, text) => callback(text))
  },
  onResult(callback) {
    ipcRenderer.on("dobase:find-result", (event, result) => callback(result))
  },
})
