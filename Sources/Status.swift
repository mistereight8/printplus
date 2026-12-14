import Cocoa

/// Icona con le quattro gocce CMYK nella barra in alto: clic = finestra, clic destro = menu, trascina PDF = stampa.
final class StatusController: NSObject, NSMenuDelegate, NSWindowDelegate, NSDraggingDestination {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private var timer: Timer?

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.button?.image = StatusController.icon()
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "Print+ — clic: apri · clic destro: menu · trascina qui i PDF da stampare"
        setupDrop()
        DispatchQueue.main.async { self.setupDrop() }   // la finestra del pulsante a volte nasce dopo
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.refreshStatus() }
    }

    /// Quattro gocce: ciano, magenta, giallo, nero (grigio chiaro con la barra scura).
    static func icon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let dark = NSAppearance.current.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let cols: [NSColor] = [
                NSColor(calibratedRed: 0, green: 160 / 255, blue: 227 / 255, alpha: 1),
                NSColor(calibratedRed: 229 / 255, green: 0, blue: 126 / 255, alpha: 1),
                NSColor(calibratedRed: 1, green: 221 / 255, blue: 0, alpha: 1),
                dark ? NSColor(calibratedWhite: 0.86, alpha: 1) : NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.11, alpha: 1),
            ]
            let centers = [NSPoint(x: 5, y: 5), NSPoint(x: 13, y: 5), NSPoint(x: 5, y: 13), NSPoint(x: 13, y: 13)]
            for (c, col) in zip(centers, cols) {
                col.setFill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 3.3, y: c.y - 3.3, width: 6.6, height: 6.6)).fill()
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    private func setupDrop() {
        guard let w = item.button?.window else { return }
        w.registerForDraggedTypes([.fileURL])
        w.delegate = self
    }

    @objc private func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            MainWindow.shared.show()
        }
    }

    // MARK: Trascinamento sull'icona

    private func pdfs(_ s: NSDraggingInfo) -> [URL] {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension.lowercased() == "pdf" || ImageSheet.isImage($0) }
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if pdfs(sender).isEmpty { return [] }
        item.button?.highlight(true)
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return pdfs(sender).isEmpty ? [] : .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        item.button?.highlight(false)
    }

    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { return true }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        item.button?.highlight(false)
        let u = pdfs(sender)
        guard !u.isEmpty else { return false }
        DispatchQueue.main.async { MainWindow.shared.open(u) }
        return true
    }

    // MARK: Menu

    private func refreshStatus() {
        DispatchQueue.global().async {
            _ = try? Api.shared.handle("/api/status", [:])
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(action("Apri Print+", #selector(openMain)))
        menu.addItem(action("Stampa PDF…", #selector(choose)))
        menu.addItem(.separator())

        let st = Api.shared.lastStatus
        let s = Api.shared.settings()
        let printer = dstr(s["printer"])
        menu.addItem(disabled(printer.isEmpty ? "Nessuna stampante scelta" : "Stampante: " + printer))
        if let ipp = st["ipp"] as? [String: Any] {
            var line = "Stato: " + dstr(ipp["state"])
            if let r = ipp["reasons"] as? [String], !r.isEmpty { line += " ⚠︎ " + r.joined(separator: ", ") }
            menu.addItem(disabled(line))
            for m in (ipp["markers"] as? [[String: Any]]) ?? [] {
                let lv = Int(dnum(m["level"], -1))
                let bars = lv < 0 ? "?" : String(repeating: "▮", count: max(0, min(10, (lv + 5) / 10)))
                    + String(repeating: "▯", count: max(0, 10 - min(10, (lv + 5) / 10)))
                menu.addItem(disabled("   " + dstr(m["name"]) + "  " + bars + (lv < 0 ? "" : "  \(lv)%")))
            }
        } else if st["ipp_error"] != nil {
            menu.addItem(disabled("Stato plotter non disponibile"))
        }
        let q = (st["queue"] as? [Any])?.count ?? 0
        menu.addItem(disabled(q == 0 ? "Nessun lavoro in coda" : "In coda: \(q) lavor\(q == 1 ? "o" : "i")"))
        menu.addItem(action("Aggiorna stato", #selector(refreshNow)))
        menu.addItem(.separator())

        let login = action("Apri all'avvio del Mac", #selector(toggleLogin))
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)
        menu.addItem(action("Cartella registro e impostazioni", #selector(openData)))
        menu.addItem(.separator())
        menu.addItem(disabled("Print+ \(Api.version)"))
        menu.addItem(action("Esci da Print+", #selector(quit)))
        refreshStatus()
    }

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc private func openMain() { MainWindow.shared.show() }
    @objc private func choose() { MainWindow.shared.choosePDFs() }
    @objc private func refreshNow() { refreshStatus() }
    @objc private func openData() { NSWorkspace.shared.open(Api.shared.baseDir) }
    @objc private func toggleLogin() { LoginItem.setEnabled(!LoginItem.isEnabled) }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Avvio automatico tramite LaunchAgent dell'utente (funziona da 10.14 in poi), come in Hyper+.
enum LoginItem {
    static let label = "it.signorottoandpartners.printplus"
    static var plistURL: URL {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        return FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ on: Bool) {
        let fm = FileManager.default
        if on {
            try? fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let dict: NSDictionary = [
                "Label": label,
                "ProgramArguments": ["/usr/bin/open", "-g", "-a", Bundle.main.bundlePath, "--args", "--login"],
                "RunAtLoad": true,
            ]
            _ = dict.write(to: plistURL, atomically: true)
        } else {
            try? fm.removeItem(at: plistURL)
        }
    }
}
