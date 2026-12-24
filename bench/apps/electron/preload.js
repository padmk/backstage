const { contextBridge, ipcRenderer } = require("electron")
contextBridge.exposeInMainWorld("trial", { log: (event, detail) => ipcRenderer.send("log", event, detail) })
