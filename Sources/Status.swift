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
        NotificationCenter.default.addObserver(forName: Notification.Name("PrintPlusIcon"), object: nil, queue: .main) { [weak self] _ in
            self?.item.button?.image = StatusController.icon()
        }
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "Print+ — clic: apri · clic destro: menu · trascina qui i PDF da stampare"
        setupDrop()
        DispatchQueue.main.async { self.setupDrop() }   // la finestra del pulsante a volte nasce dopo
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in self?.refreshStatus() }
    }

    /// Icona nella barra: «croce» (la + a quattro colori, come l'icona dell'app), «croce_punti» (con un punto
    /// colorato in ogni spazio della croce) oppure «gocce» (i quattro punti). Il nero diventa grigio chiaro con la barra scura.
    static func icon() -> NSImage {
        let style = dstr(Api.shared.settings()["baricon"], "foglio")
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let dark = NSAppearance.current.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let C = NSColor(calibratedRed: 0, green: 160 / 255, blue: 227 / 255, alpha: 1)
            let M = NSColor(calibratedRed: 229 / 255, green: 0, blue: 126 / 255, alpha: 1)
            let Y = NSColor(calibratedRed: 1, green: 221 / 255, blue: 0, alpha: 1)
            let K = dark ? NSColor(calibratedWhite: 0.86, alpha: 1) : NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.11, alpha: 1)
            func arm(_ pts: [NSPoint], _ col: NSColor) {
                let p = NSBezierPath(); p.move(to: pts[0]); for q in pts.dropFirst() { p.line(to: q) }; p.close(); col.setFill(); p.fill()
            }
            if style == "foglio" {
                // «+» dentro il foglio, tratto sottile come le icone di Hyper+, con i quattro angoli CMYK
                let ink = dark ? NSColor.white : NSColor.black
                let f = NSBezierPath(rect: NSRect(x: 2.2, y: 2.2, width: 13.6, height: 13.6))
                f.lineWidth = 1.5; f.lineJoinStyle = .miter; ink.setStroke(); f.stroke()
                let p = NSBezierPath(); p.lineWidth = 1.6; p.lineCapStyle = .butt
                p.move(to: NSPoint(x: 9, y: 5.3)); p.line(to: NSPoint(x: 9, y: 12.7))
                p.move(to: NSPoint(x: 5.3, y: 9)); p.line(to: NSPoint(x: 12.7, y: 9))
                p.stroke()
                let r: CGFloat = 1.5
                for (q, col) in [(NSPoint(x: 2.2, y: 2.2), C), (NSPoint(x: 15.8, y: 2.2), M),
                                 (NSPoint(x: 15.8, y: 15.8), Y), (NSPoint(x: 2.2, y: 15.8), K)] {
                    col.setFill(); NSBezierPath(ovalIn: NSRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)).fill()
                }
                return true
            }
            if style == "hyper" {
                // come le icone di Hyper+ nella barra: «+» sottile (tratto 1,7, estremità nette) in inchiostro,
                // più i quattro punti CMYK negli spazi tra le aste per distinguerla
                let ink = dark ? NSColor.white : NSColor.black
                let p = NSBezierPath(); p.lineWidth = 1.7; p.lineCapStyle = .butt
                p.move(to: NSPoint(x: 9, y: 2.5)); p.line(to: NSPoint(x: 9, y: 15.5))
                p.move(to: NSPoint(x: 2.5, y: 9)); p.line(to: NSPoint(x: 15.5, y: 9))
                ink.setStroke(); p.stroke()
                let r: CGFloat = 1.45, d: CGFloat = 4.1
                for (q, col) in [(NSPoint(x: 9 - d, y: 9 - d), C), (NSPoint(x: 9 + d, y: 9 - d), M),
                                 (NSPoint(x: 9 + d, y: 9 + d), Y), (NSPoint(x: 9 - d, y: 9 + d), K)] {
                    col.setFill(); NSBezierPath(ovalIn: NSRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)).fill()
                }
                return true
            }
            if style != "gocce" {
                // «croce_punti» (predefinita): croce sottile come Hyper+, bracci CMYK, e un punto colorato in ogni spazio tra i bracci.
                // «croce»: croce piena, come l'icona dell'app.
                let thin = style != "croce"
                let c: CGFloat = 9, h: CGFloat = thin ? 0.9 : 2.2, L: CGFloat = thin ? 6.6 : 8.2
                arm([NSPoint(x: c - h, y: c - L), NSPoint(x: c + h, y: c - L), NSPoint(x: c + h, y: c - h), NSPoint(x: c, y: c), NSPoint(x: c - h, y: c - h)], C)
                arm([NSPoint(x: c + L, y: c - h), NSPoint(x: c + L, y: c + h), NSPoint(x: c + h, y: c + h), NSPoint(x: c, y: c), NSPoint(x: c + h, y: c - h)], M)
                arm([NSPoint(x: c + h, y: c + L), NSPoint(x: c - h, y: c + L), NSPoint(x: c - h, y: c + h), NSPoint(x: c, y: c), NSPoint(x: c + h, y: c + h)], Y)
                arm([NSPoint(x: c - L, y: c + h), NSPoint(x: c - L, y: c - h), NSPoint(x: c - h, y: c - h), NSPoint(x: c, y: c), NSPoint(x: c - h, y: c + h)], K)
                if thin {
                    let r: CGFloat = 1.35, d: CGFloat = 4
                    for (p, col) in [(NSPoint(x: c - d, y: c - d), C), (NSPoint(x: c + d, y: c - d), M),
                                     (NSPoint(x: c + d, y: c + d), Y), (NSPoint(x: c - d, y: c + d), K)] {
                        col.setFill(); NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
                    }
                }
                return true
            }
            _ = dark
            return gocce()
        }
        img.isTemplate = false
        return img
    }

    static func gocce() -> Bool {
        do {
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
