// The web page of the trial in Electron, which logs to the file named by the last argument.
const { app, BrowserWindow, ipcMain, Menu } = require("electron")
const fs = require("node:fs"), path = require("node:path")
const file = path.join(path.dirname(app.getAppPath()), "trial.jsonl")
const log = (event, detail = "") => fs.appendFileSync(file, JSON.stringify({ event, detail }) + "\n")
app.whenReady().then(() => {
  Menu.setApplicationMenu(Menu.buildFromTemplate([{ role: "appMenu" }, { role: "editMenu" }, { label: "Trial", submenu: [
    { label: "Run Command", accelerator: "Cmd+Shift+R", click: () => log("menu") }] }]))
  ipcMain.on("log", (_, event, detail) => log(event, detail))
  const window = new BrowserWindow({ width: 760, height: 660, x: 200, y: 150, title: "Backstage Web Trial", webPreferences: { preload: path.join(__dirname, "preload.js") } })
  window.on("focus", () => log("focused"))
  window.loadFile("page.html")
})
