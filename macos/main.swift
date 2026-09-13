// Entry point. Everything else lives in ClawdmeterBar.swift — see the note at
// the bottom of that file for why this is split out.
import Cocoa

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
