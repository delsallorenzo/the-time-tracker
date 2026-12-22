import AppKit
import ServiceManagement
import SwiftUI

let home = NSHomeDirectory()

func fmtTotal(_ secs: Int) -> String {
    let m = Int(Double(secs) / 60.0 + 0.5)
    if m >= 60 { return "\(m / 60)h \(m % 60)min" }
    return "\(m)min"
}

/// Oggi da ttt (rispetta regole, eccezioni e ignored): (totale, [(container, secs)]).
func today() -> (total: Int, containers: [(String, Int)])? {
    let out = Store.ttt(["daily", "--json"])
    guard let d = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
          let t = d["total"] as? Int, let cs = d["containers"] as? [[String: Any]] else { return nil }
    if let o = d["other_name"] as? String { DispatchQueue.main.async { otherLabel = o } }
    return (t, cs.compactMap { c in
        guard let n = c["name"] as? String, let s = c["secs"] as? Int, n != ignored,
              (c["archived"] as? String ?? "").isEmpty else { return nil }  // archiviati: fuori dal menu
        return (n, s)
    })
}

/// Etichetta di "other" vista dalla menubar (aggiornata a ogni lettura).
var otherLabel = "general"
func label(_ k: String) -> String { k == "other" ? otherLabel : k }

/// Cosa mostrare in barra (tasto destro): "total" e/o nomi di container; vuoto = totale.
var menubarShow: [String] {
    get { UserDefaults.standard.stringArray(forKey: "menubarShow") ?? ["total"] }
    set { UserDefaults.standard.set(newValue, forKey: "menubarShow") }
}

func menubarTitle(_ t: (total: Int, containers: [(String, Int)])?) -> String {
    guard let t else { return "..." }
    let secs = Dictionary(t.containers, uniquingKeysWith: +)
    let parts = menubarShow.compactMap { k in
        k == "total" ? fmtTotal(t.total) : secs[k].map { "\(label(k)) \(fmtTotal($0))" }
    }
    return parts.isEmpty ? fmtTotal(t.total) : parts.joined(separator: " · ")
}

@MainActor class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var item: NSStatusItem!
    let store = Store()
    var window: NSWindow?
    var last: (total: Int, containers: [(String, Int)])?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // una sola istanza: la nuova (es. riavvio della menubar) chiude la vecchia
        if let id = Bundle.main.bundleIdentifier {
            for other in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where other != NSRunningApplication.current { other.terminate() }
        }
        migratePrefs()
        if Store.standalone { setUpStandalone() }
        NSApp.mainMenu = mainMenu()
        NSApp.setActivationPolicy(.accessory)  // nel Dock solo con la finestra aperta
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        update()
        Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { _ in
            MainActor.assumeIsolated { self.update() }
        }
        if CommandLine.arguments.contains("--open") { openWindow() }
        // --snapshot FILE: PNG della finestra dopo 3 s e uscita (verifica senza permessi di schermo)
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            if UserDefaults.standard.bool(forKey: "dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }  // -dark 1
            openWindow()
            // -keys "125,125,s18": tasti simulati (s = con ⇧) prima dello scatto, per le verifiche
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    for k in (UserDefaults.standard.string(forKey: "keys") ?? "").split(separator: ",") {
                        _ = self.store.key(UInt16(k.trimmingCharacters(in: CharacterSet(charactersIn: "s"))) ?? 0,
                                           shift: k.hasPrefix("s"))
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    // la finestra intera (toolbar compresa): di una finestra propria non serve il permesso di schermo
                    typealias Shot = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
                    guard let w = self.window, let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                          let img = unsafeBitCast(f, to: Shot.self)(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue()
                    else { exit(1) }
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: path))
                    exit(0)
                }
            }
        }
    }

    func update() {
        Task {
            last = await Task.detached { today() }.value
            item.button?.title = menubarTitle(last)
        }
        if window?.isVisible == true && store.offset == 0 { store.reload() }  // i periodi passati non crescono
    }

    @objc func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let head = menu.addItem(withTitle: "Show in menu bar", action: nil, keyEquivalent: "")
            head.isEnabled = false
            for key in ["total"] + (last?.containers.map(\.0) ?? []) {
                let mi = menu.addItem(withTitle: key == "total" ? "Total" : label(key),
                                      action: #selector(toggleShow(_:)), keyEquivalent: "")
                mi.target = self
                mi.representedObject = key
                mi.state = menubarShow.contains(key) ? .on : .off
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Open in Terminal", action: #selector(openLive), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil  // il click sinistro torna ad aprire la finestra
        } else {
            openWindow()
        }
    }

    /// Accende/spegne una voce in barra, nell'ordine del menu (totale prima).
    @objc func toggleShow(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        var show = menubarShow
        if let i = show.firstIndex(of: key) { show.remove(at: i) } else { show.append(key) }
        let order = ["total"] + (last?.containers.map(\.0) ?? [])
        menubarShow = show.sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
        item.button?.title = menubarTitle(last)
    }

    /// Dock/Launchpad/Finder sull'app gia' aperta: mostra la finestra.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openWindow()
        return true
    }

    /// Finestra chiusa: via dal Dock, resta la menubar.
    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    /// App scaricata dal DMG: avvia il tracker (LaunchAgent) e apri l'app al login, la prima volta.
    func setUpStandalone() {
        let agent = home + "/Library/LaunchAgents/com.usage.tracker.plist"
        if !FileManager.default.fileExists(atPath: agent) {
            Task.detached { _ = Store.ttt(["tracker", "on"]) }
        }
        if !UserDefaults.standard.bool(forKey: "loginItemSet") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "loginItemSet")
        }
    }

    /// Le preferenze del vecchio binario `menubar` passano all'app (layout, gruppi chiusi, barra).
    func migratePrefs() {
        let d = UserDefaults.standard
        guard Bundle.main.bundleIdentifier != nil, d.object(forKey: "migrated") == nil,
              let old = UserDefaults(suiteName: "menubar") else { return }
        for k in ["layout", "collapsedApps", "menubarShow", "NSWindow Frame ttt.window"] {
            if let v = old.object(forKey: k) { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "migrated")
    }

    func mainMenu() -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = m
            main.addItem(top)
        }
        let name = "The Time Tracker"
        sub(name, [NSMenuItem(title: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
                   .separator(),
                   NSMenuItem(title: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
                   NSMenuItem(title: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")])
        // Edit: serve a copia/incolla nel campo "New container" (⌘Z resta l'annulla della finestra)
        let undo = NSMenuItem(title: "Undo Move", action: #selector(undoMove), keyEquivalent: "z")
        undo.target = self
        sub("Edit", [undo, .separator(), NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
                     NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
                     NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
                     NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")])
        sub("Window", [NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
                       NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")])
        return main
    }

    @objc func undoMove() {
        if let t = window?.firstResponder as? NSText { t.undoManager?.undo() } else { store.undo() }  // in un campo: il testo
    }

    func openWindow() {
        NSApp.setActivationPolicy(.regular)  // con la finestra aperta l'app sta nel Dock
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 760),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "TTT"
            w.isReleasedWhenClosed = false
            w.delegate = self
            let host = NSHostingView(rootView: ContentView(store: store))
            host.sceneBridgingOptions = [.toolbars]  // la toolbar SwiftUI diventa quella di sistema (Liquid Glass)
            w.contentView = host
            w.titleVisibility = .hidden
            w.toolbarStyle = .unified
            w.setFrameAutosaveName("ttt.window")
            if w.frame.origin == .zero { w.center() }
            window = w
            // tasti della vista colonne; mai mentre si scrive in un campo (popup "New container")
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
                MainActor.assumeIsolated {
                    guard let self, ev.window === self.window, self.store.layout == "columns",
                          !(self.window?.firstResponder is NSText),
                          ev.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return ev }
                    return self.store.key(ev.keyCode, shift: ev.modifierFlags.contains(.shift)) ? nil : ev
                }
            }
        }
        store.forget()
        store.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func openLive() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"Terminal\" to do script \"\(home)/.local/bin/ttt\"",
                       "-e", "tell application \"Terminal\" to activate"]
        try? p.run()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
