import AppKit

// Pickleball Photos: a menu bar helper that gives Pickleball Screensaver's
// Picture Reveal access to a Photos album. See PhotosBridge.swift for why it
// exists and how the saver reads what it exports.
let app = NSApplication.shared
let delegate = HelperAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
