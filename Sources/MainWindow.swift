import Cocoa
import WebKit

/// WKWebView che accetta PDF trascinati (anche nella finestra, oltre che sull'icona).
final class DropWebView: WKWebView {
    var onFiles: (([URL]) -> Void)?

    private func pdfs(_ s: NSDraggingInfo) -> [URL] {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension.lowercased() == "pdf" || ImageSheet.isImage($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return pdfs(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return pdfs(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let u = pdfs(sender)
        if u.isEmpty { return super.performDragOperation(sender) }
        onFiles?(u)
        return true
    }
}

/// Finestra principale: l'interfaccia HTML (ui.html) con un ponte verso Swift.
final class MainWindow: NSObject, NSWindowDelegate, WKScriptMessageHandler, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate {
    static let shared = MainWindow()

    private var window: NSWindow?
    private var web: DropWebView?
    private var ready = false
    private var pending: [URL] = []
    private let work = DispatchQueue(label: "printplus.api", attributes: .concurrent)
    private var stopped = Set<ObjectIdentifier>()

    var isVisible: Bool { return window?.isVisible ?? false }

    func show() {
        if window == nil { build() }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Apre la finestra e aggiunge dei PDF all'elenco.
    func open(_ urls: [URL]) {
        show()
        if ready { add(urls) } else { pending += urls }
    }

    func choosePDFs() {
        show()
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedFileTypes = ["pdf", "printplus"] + Array(ImageSheet.extensions) + Array(Api.rawExtensions)
        p.message = "Scegli le tavole PDF o le immagini da stampare"
        p.beginSheetModal(for: window!) { r in
            if r == .OK { self.add(p.urls) }
        }
    }

    private func build() {
        let conf = WKWebViewConfiguration()
        conf.setURLSchemeHandler(self, forURLScheme: "pp")
        conf.userContentController.add(self, name: "pp")
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Print+"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.minSize = NSSize(width: 1000, height: 650)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setFrameAutosaveName("PrintPlusMain")
        if w.frame.origin == .zero { w.center() }
        let v = DropWebView(frame: w.contentView!.bounds, configuration: conf)
        v.autoresizingMask = [.width, .height]
        v.navigationDelegate = self
        v.uiDelegate = self
        v.onFiles = { [weak self] urls in self?.add(urls) }
        v.registerForDraggedTypes([.fileURL])
        w.contentView?.addSubview(v)
        // striscia in alto per trascinare la finestra (sopra la pagina, come la barra del titolo)
        let strip = DragStrip(frame: NSRect(x: 0, y: w.contentView!.bounds.height - 38, width: w.contentView!.bounds.width, height: 38))
        strip.autoresizingMask = [.width, .minYMargin]
        w.contentView?.addSubview(strip)
        window = w
        web = v
        v.load(URLRequest(url: URL(string: "pp://app/index.html")!))
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        if !pending.isEmpty { add(pending); pending = [] }
    }

    /// Link esterni (es. pannello web del plotter) nel browser.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = navigationAction.request.url, let s = u.scheme, s == "http" || s == "https" {
            NSWorkspace.shared.open(u)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url { NSWorkspace.shared.open(u) }
        return nil
    }

    // MARK: File

    private var imageBatches: [String: [URL]] = [:]

    func add(_ urls: [URL]) {
        let imgs = urls.filter { ImageSheet.isImage($0) }
        let raws = urls.filter { Api.rawExtensions.contains($0.pathExtension.lowercased()) }
        let projects = urls.filter { $0.pathExtension.lowercased() == "printplus" }
        let pdfs = urls.filter { !ImageSheet.isImage($0) && !Api.rawExtensions.contains($0.pathExtension.lowercased())
            && $0.pathExtension.lowercased() != "printplus" }
        for u in raws { js("window.__raw(\(Bridge.json(Api.shared.addRaw(u))))") }
        for u in projects { openProject(u) }
        if !imgs.isEmpty {
            let token = UUID().uuidString
            imageBatches[token] = imgs
            let names = imgs.prefix(8).map { $0.lastPathComponent }
            js("window.__images(\(Bridge.json(["token": token, "count": imgs.count, "names": names])))")
        }
        work.async {
            for u in pdfs {
                let r = Api.shared.addFile(u)
                DispatchQueue.main.async { self.js("window.__added(\(Bridge.json(r)))") }
            }
        }
    }

    private func js(_ code: String) {
        web?.evaluateJavaScript(code, completionHandler: nil)
    }

    // MARK: Ponte JS -> Swift

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any] else { return }
        let id = Int(dnum(m["id"]))
        let path = dstr(m["path"])
        var data: [String: Any] = [:]
        if let s = m["data"] as? String, let d = s.data(using: .utf8),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { data = o }

        // richieste che aprono finestre del Mac: sul main thread
        switch path {
        case "/api/open":
            choosePDFs(); reply(id, ["ok": true]); return
        case "/api/apri":
            if let u = URL(string: dstr(data["url"])) { NSWorkspace.shared.open(u) }
            reply(id, ["ok": true]); return
        case "/api/archive_open":
            let aid = dstr(data["id"])
            let dir = Api.shared.archiveDir.appendingPathComponent(aid)
            if aid.range(of: "^[A-Za-z0-9_\\-]+$", options: .regularExpression) != nil, FileManager.default.fileExists(atPath: dir.path) {
                NSWorkspace.shared.open(dir)
            }
            reply(id, ["ok": true]); return
        case "/api/reveal":
            let log = Api.shared.logURL
            if FileManager.default.fileExists(atPath: log.path) {
                NSWorkspace.shared.activateFileViewerSelecting([log])
            } else {
                NSWorkspace.shared.open(Api.shared.baseDir)
            }
            reply(id, ["ok": true]); return
        case "/api/quit":
            reply(id, ["ok": true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return
        case "/api/images":
            let token = dstr(data["token"])
            guard let urls = imageBatches.removeValue(forKey: token) else { reply(id, ["error": "immagini non più disponibili"]); return }
            var o = ImageSheet.Options()
            o.perPage = max(1, Int(dnum(data["per"], 4)))
            o.format = dstr(data["format"], "A4")
            o.orient = dstr(data["orient"], "auto")
            o.margin = dnum(data["margin"], 10)
            o.gap = dnum(data["gap"], 5)
            o.captions = dbool(data["captions"])
            o.template = dstr(data["template"], "griglia")
            o.title = dstr(data["title"])
            o.project = dstr(data["project"])
            o.logo = dstr(data["logo"], dstr(Api.shared.settings()["logo"], "Logo-signorotto"))
            let scanColour = dbool(data["scan_colour"])
            work.async {
                var res: [String: Any]
                do {
                    let f = DateFormatter(); f.dateFormat = "HHmmss"
                    let out = Api.shared.outDir.appendingPathComponent("Immagini \(urls.count) - \(o.perPage) per \(o.format) \(f.string(from: Date())).pdf")
                    if o.template == "scanner" {
                        let (n, notes, dir) = try Scanner.build(urls, paper: o.format, colour: scanColour, to: out)
                        res = Api.shared.addFile(out, name: "Scansione \(n == 1 ? "" : "(\(n)) ")\(f.string(from: Date())).pdf")
                        res["scan"] = ["n": n, "notes": notes, "dir": dir.path]
                    } else {
                        _ = try ImageSheet.build(urls, o, to: out)
                        res = Api.shared.addFile(out)
                    }
                } catch let e as LayoutError {
                    res = ["error": e.message]
                } catch {
                    res = ["error": "\(error)"]
                }
                DispatchQueue.main.async { self.reply(id, res) }
            }
            return
        case "/api/project_save":
            saveProject(id, data); return
        case "/api/project_open":
            let p = NSOpenPanel()
            p.allowedFileTypes = ["printplus"]
            p.message = "Apri un progetto di stampa Print+"
            p.beginSheetModal(for: window!) { r in
                if r == .OK, let u = p.url { self.openProject(u) }
                self.reply(id, ["ok": true])
            }
            return
        case "/api/close":
            window?.performClose(nil); reply(id, ["ok": true]); return
        default: break
        }

        work.async {
            var res: Any
            do {
                if path == "/api/print" {
                    res = try Api.shared.job(data, export: false) { i, n, msg in
                        DispatchQueue.main.async { self.js("window.__progress && window.__progress(\(i), \(n), \(Bridge.json(msg)))") }
                    }
                } else {
                    res = try Api.shared.handle(path, data)
                }
            } catch let e as LayoutError {
                res = ["error": e.message]
            } catch {
                res = ["error": "\(error)"]
            }
            if path == "/api/export", let r = res as? [String: Any], var p = r["path"] as? String {
                var name = dstr(r["name"])
                if dbool(data["flatten"]) {
                    do {
                        let u = try Protect.flatten(URL(fileURLWithPath: p), dpi: dnum(data["dpi"], 200), watermark: dstr(data["watermark"]), lock: dbool(data["lock"]))
                        p = u.path; name = u.lastPathComponent
                    } catch let e as LayoutError {
                        DispatchQueue.main.async { self.reply(id, ["error": e.message]) }; return
                    } catch {
                        DispatchQueue.main.async { self.reply(id, ["error": "\(error)"]) }; return
                    }
                }
                let nm = name
                let pp = p
                DispatchQueue.main.async { self.saveExport(id, pp, nm, Int(dnum(r["n"]))) }
                return
            }
            DispatchQueue.main.async { self.reply(id, res) }
        }
    }

    // MARK: Progetto di stampa (.printplus): tavole, file, impostazioni, commessa

    private func saveProject(_ id: Int, _ data: [String: Any]) {
        guard let w = window else { return }
        let p = NSSavePanel()
        let c = dstr(data["commessa"]).trimmingCharacters(in: .whitespaces)
        p.nameFieldStringValue = (c.isEmpty ? "Stampa" : c) + ".printplus"
        p.allowedFileTypes = ["printplus"]
        p.beginSheetModal(for: w) { r in
            guard r == .OK, let dest = p.url else { self.reply(id, ["saved": ""]); return }
            var proj = data
            var paths: [String: String] = [:]
            for it in (data["items"] as? [[String: Any]]) ?? [] {
                let fid = dstr(it["file"])
                if let f = Api.shared.files[fid] { paths[fid] = (f.origin ?? f.url).path }
            }
            proj["paths"] = paths
            proj["version"] = 1
            if let d = try? JSONSerialization.data(withJSONObject: proj, options: [.prettyPrinted]) {
                do { try d.write(to: dest); self.reply(id, ["saved": dest.path]) }
                catch { self.reply(id, ["error": "salvataggio non riuscito: \(error.localizedDescription)"]) }
            }
        }
    }

    func openProject(_ url: URL) {
        show()
        work.async {
            guard let d = try? Data(contentsOf: url), var o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                DispatchQueue.main.async { self.js("window.__project({error:'Progetto non leggibile'})") }
                return
            }
            var map: [String: [String: Any]] = [:], missing: [String] = []
            for (old, path) in (o["paths"] as? [String: String]) ?? [:] {
                let r = Api.shared.addFile(URL(fileURLWithPath: path))
                if r["id"] != nil { map[old] = r } else { missing.append((path as NSString).lastPathComponent) }
            }
            var items: [[String: Any]] = []
            for var it in (o["items"] as? [[String: Any]]) ?? [] {
                guard let r = map[dstr(it["file"])] else { continue }
                it["file"] = r["id"]
                items.append(it)
            }
            o["items"] = items
            o["files"] = Array(map.values)
            o["missing"] = missing
            o["name"] = url.deletingPathExtension().lastPathComponent
            DispatchQueue.main.async { self.js("window.__project(\(Bridge.json(o)))") }
        }
    }

    private func saveExport(_ id: Int, _ path: String, _ name: String, _ n: Int) {
        guard let w = window else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.allowedFileTypes = ["pdf"]
        p.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        p.beginSheetModal(for: w) { r in
            guard r == .OK, let dest = p.url else { self.reply(id, ["saved": ""]); return }
            let fm = FileManager.default
            try? fm.removeItem(at: dest)
            do {
                try fm.copyItem(at: URL(fileURLWithPath: path), to: dest)
                NSWorkspace.shared.activateFileViewerSelecting([dest])
                self.reply(id, ["saved": dest.path, "n": n])
            } catch {
                self.reply(id, ["error": "salvataggio non riuscito: \(error.localizedDescription)"])
            }
        }
    }

    private func reply(_ id: Int, _ obj: Any) {
        js("window.__reply(\(id), \(Bridge.json(obj)))")
    }

    // MARK: Schema pp:// (pagina e miniature)

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }
        let key = ObjectIdentifier(urlSchemeTask)
        let path = url.path

        func send(_ data: Data?, _ mime: String) {
            DispatchQueue.main.async {
                if self.stopped.remove(key) != nil { return }
                if let d = data {
                    let r = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                            headerFields: ["Content-Type": mime, "Content-Length": "\(d.count)",
                                                           "Cache-Control": "no-store"])!
                    urlSchemeTask.didReceive(r)
                    urlSchemeTask.didReceive(d)
                    urlSchemeTask.didFinish()
                } else {
                    let r = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!
                    urlSchemeTask.didReceive(r)
                    urlSchemeTask.didFinish()
                }
            }
        }

        if path == "/" || path == "/index.html" {
            let u = Bundle.main.url(forResource: "ui", withExtension: "html")
            send(u.flatMap { try? Data(contentsOf: $0) }, "text/html; charset=utf-8")
            return
        }
        if path.hasPrefix("/art/") {
            let name = "art-" + (path as NSString).lastPathComponent.replacingOccurrences(of: ".jpg", with: "")
            send(Bundle.main.url(forResource: name, withExtension: "jpg").flatMap { try? Data(contentsOf: $0) }, "image/jpeg")
            return
        }
        if path.hasPrefix("/logo/") {
            let name = (path as NSString).lastPathComponent.replacingOccurrences(of: ".png", with: "")
            send(Bundle.main.url(forResource: name, withExtension: "png").flatMap { try? Data(contentsOf: $0) }, "image/png")
            return
        }
        let parts = path.split(separator: "/").map(String.init)   // thumb, <id>, <n>.png
        if parts.count == 4, parts[0] == "page", let n = Int(parts[2]),
           let sz = Int(parts[3].replacingOccurrences(of: ".png", with: "")) {
            work.async { send(Api.shared.thumbnail(id: parts[1], page: n, size: CGFloat(min(6000, max(200, sz)))), "image/png") }
            return
        }
        if parts.count == 3, parts[0] == "thumb", let n = Int(parts[2].replacingOccurrences(of: ".png", with: "")) {
            work.async { send(Api.shared.thumbnail(id: parts[1], page: n), "image/png") }
            return
        }
        send(nil, "text/plain")
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(urlSchemeTask))
    }
}

/// Zona trasparente che sposta la finestra (la barra del titolo è nascosta).
final class DragStrip: NSView {
    override var mouseDownCanMoveWindow: Bool { return true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }
}

enum Bridge {
    /// Oggetto -> testo JSON valido anche come espressione JavaScript.
    static func json(_ obj: Any) -> String {
        if let s = obj as? String {
            if let d = try? JSONSerialization.data(withJSONObject: [s]), let t = String(data: d, encoding: .utf8) {
                return String(t.dropFirst().dropLast())
            }
            return "\"\""
        }
        if JSONSerialization.isValidJSONObject(obj), let d = try? JSONSerialization.data(withJSONObject: obj),
           let t = String(data: d, encoding: .utf8) {
            return t.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        }
        return "null"
    }
}
