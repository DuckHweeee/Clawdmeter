// Swift only allows top-level code in main.swift — same split as the menu bar
// app, so HostApp.swift stays linkable on its own.
import AppKit

let app = NSApplication.shared
let delegate = HostDelegate()
app.delegate = delegate
app.run()
