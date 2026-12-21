import Cocoa
import Quartz

/// Dati dell'app: impostazioni, registro, file caricati. Le richieste arrivano dall'interfaccia (ui.html).
final class Api {
    static let shared = Api()
    static let version: String = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"

    let fm = FileManager.default
    let baseDir: URL       // ~/Documents/Print+
    let outDir: URL
    var settingsURL: URL { return baseDir.appendingPathComponent("impostazioni.json") }
    var logURL: URL { return baseDir.appendingPathComponent("registro_stampe.csv") }

    /// Coda seriale per tutto ciò che tocca i PDF (PDFKit non è thread-safe).
    let pdfQueue = DispatchQueue(label: "printplus.pdf")
    private(set) var files: [String: LoadedPDF] = [:]
    private var colorCache: [String: Bool] = [:]   // "id:pagina" -> a colori (accesso solo da pdfQueue)

    /// La pagina è a colori? (chiamare dentro pdfQueue)
    func pageIsColor(_ f: LoadedPDF, _ page: Int) -> Bool {
        let k = "\(f.id):\(page)"
        if let v = colorCache[k] { return v }
        let v = Thumbs.isColor(f, page: page)
        colorCache[k] = v
        return v
    }

    /// Colore da usare per un foglio: "auto" = scala di grigi se tutte le sue tavole sono in bianco e nero.
    func sheetColor(_ sh: Sheet, _ refs: [String: Ref], _ st: [String: Any]) -> String {
        let c = dstr(st["color"], "color")
        if c != "auto" { return c }
        for p in sh.places { if let r = refs[p.ref], pageIsColor(r.file, r.page) { return "color" } }
        return "monochrome"
    }
    var lastStatus: [String: Any] = [:]

    static let defaults: [String: Any] = [
        "printer": "", "printer_host": "", "roll_width": 914, "margin": 5, "gap": 6, "max_len": 2500,
        "nesting": true, "oversize": true, "orient": "verticale", "cutmarks": true, "label": false,
        "color": "color", "quality": "", "extra": "", "dry_run": true, "costo_mq": 0,
        "presets": [String: Any](),
    ]
    static let presetKeys = ["orient", "nesting", "oversize", "cutmarks", "label", "color", "quality", "extra", "gap", "max_len"]

    private init() {
        let home = fm.homeDirectoryForCurrentUser
        baseDir = home.appendingPathComponent("Documents/Print+")
        outDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("printplus/out")
        migrate(from: home.appendingPathComponent("Documents/Signorstampatutto"))
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .utility).async { self.cleanArchive() }
    }

    // MARK: Archivio dei lavori (ristampa identica)

    var archiveDir: URL { return baseDir.appendingPathComponent("Archivio") }

    /// Cancella le stampe archiviate più vecchie dei giorni impostati (0 = mai).
    func cleanArchive() {
        let days = dnum(settings()["archive_days"], 60)
        guard days > 0, let list = try? fm.contentsOfDirectory(at: archiveDir, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let limit = Date().addingTimeInterval(-days * 86400)
        for u in list {
            let d = (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            if d < limit { try? fm.removeItem(at: u) }
        }
    }

    func archive(_ id: String, _ info: [String: Any], pdfs: [URL]) {
        let dir = archiveDir.appendingPathComponent(id)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for u in pdfs { try? fm.copyItem(at: u, to: dir.appendingPathComponent(u.lastPathComponent)) }
        if let d = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
            try? d.write(to: dir.appendingPathComponent("lavoro.json"))
        }
    }

    func archiveList() -> [[String: Any]] {
        guard let list = try? fm.contentsOfDirectory(atPath: archiveDir.path) else { return [] }
        var out: [[String: Any]] = []
        for id in list.sorted(by: >) {
            let u = archiveDir.appendingPathComponent(id).appendingPathComponent("lavoro.json")
            guard let d = try? Data(contentsOf: u), var o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            o["id"] = id
            o.removeValue(forKey: "jobs"); o.removeValue(forKey: "rows")
            out.append(o)
            if out.count >= 300 { break }
        }
        return out
    }

    /// Ristampa identica di un lavoro archiviato (stessi fogli, stesse opzioni), anche su un'altra stampante.
    func reprint(_ id: String, printer: String) throws -> [String: Any] {
        guard id.range(of: "^[A-Za-z0-9_\\-]+$", options: .regularExpression) != nil else { throw LayoutError(message: "lavoro non valido") }
        let dir = archiveDir.appendingPathComponent(id)
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("lavoro.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw LayoutError(message: "lavoro non trovato nell'archivio") }
        let pr = printer.isEmpty ? dstr(o["printer"]) : printer
        var ids: [String] = [], lines: [String] = [], failed = 0
        for j in (o["jobs"] as? [[String: Any]]) ?? [] {
            var args = ((j["args"] as? [Any]) ?? []).map { dstr($0) }
            if let k = args.firstIndex(of: "-d"), k + 1 < args.count { args[k + 1] = pr }
            args.append(dir.appendingPathComponent(dstr(j["file"])).path)
            let r = PrintSys.run("/usr/bin/lp", args)
            if r.code != 0 { failed += 1 }
            if let m = r.out.range(of: "request id is ([^ ]+)", options: .regularExpression) {
                ids.append(String(r.out[m].dropFirst("request id is ".count)))
            }
            lines.append((r.code == 0 ? "OK      " : "ERRORE  ") + dstr(j["desc"]) + " — " + r.out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if failed == 0, let rows = o["rows"] as? [[Any]] {
            let lf = DateFormatter(); lf.dateFormat = "yyyy-MM-dd HH:mm"
            appendLog(rows.map { r in
                var x = r.map { dstr($0) }
                if !x.isEmpty { x[0] = lf.string(from: Date()) }
                if x.count > 2 { x[2] = x[2] + " (ristampa)" }
                return x
            })
        }
        return ["log": lines.joined(separator: "\n"), "ids": ids, "sheets": ids.count + failed, "failed": failed, "printer": pr, "ok": failed == 0]
    }

    private func migrate(from old: URL) {
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: baseDir.path), fm.fileExists(atPath: old.path, isDirectory: &isDir), isDir.boolValue {
            try? fm.copyItem(at: old, to: baseDir)
        }
    }

    // MARK: Impostazioni

    func settings() -> [String: Any] {
        var s = Api.defaults
        if let d = try? Data(contentsOf: settingsURL),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            for (k, v) in o { s[k] = v }
        }
        return s
    }

    @discardableResult
    func saveSettings(_ upd: [String: Any]) -> [String: Any] {
        var s = settings()
        for (k, v) in upd { s[k] = v }
        if let d = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted]) {
            try? d.write(to: settingsURL)
        }
        return s
    }

    /// Tipo di stampante: "rotolo" (plotter) o "fogli" (A4/A3). Default dal nome della coda.
    static let cfgKeys = ["type", "paper", "roll_width", "margin", "sheet_margin", "costo_mq", "costo_foglio", "printer_host", "extra",
                          "driver", "nup", "sides", "tile", "overlap", "intent"]

    /// Impostazioni di una stampante: tipo ("rotolo" plotter / "fogli"), carta, rotolo, margini, costi, IP, opzioni driver.
    /// Valori di partenza dal nome della coda e dalle impostazioni generali delle versioni precedenti.
    func printerCfg(_ printer: String, _ s: [String: Any]) -> [String: Any] {
        let cfg = ((s["printers_cfg"] as? [String: Any])?[printer] as? [String: Any]) ?? [:]
        let isRoll = printer.isEmpty || printer.range(of: "designjet|t6[0-9]0|t7|t8|t9|plotter|plot",
                                                      options: [.regularExpression, .caseInsensitive]) != nil
        var out: [String: Any] = [
            "type": isRoll ? "rotolo" : "fogli",
            "paper": "auto",
            "roll_width": s["roll_width"] ?? 914, "margin": s["margin"] ?? 5, "sheet_margin": 5,
            "costo_mq": isRoll ? (s["costo_mq"] ?? 0) : 0, "costo_foglio": 0,
            "printer_host": isRoll ? (s["printer_host"] ?? "") : "", "extra": isRoll ? (s["extra"] ?? "") : "",
            "driver": [String: Any](), "nup": 1, "sides": "one-sided", "tile": false, "overlap": 10, "intent": "",
        ]
        for k in Api.cfgKeys { if let v = cfg[k] { out[k] = v } }
        // costo dello studio per il plotter: 8,50 €/m² se non è stato indicato altro
        if dstr(out["type"]) == "rotolo" && dnum(out["costo_mq"]) <= 0 { out["costo_mq"] = 8.5 }
        return out
    }

    /// Impostazioni salvate + quelle inviate dall'interfaccia per questa richiesta + quelle della stampante scelta.
    func merged(_ data: [String: Any]) -> [String: Any] {
        var s = settings()
        let given = (data["settings"] as? [String: Any]) ?? [:]
        for (k, v) in given { s[k] = v }
        let c = printerCfg(dstr(s["printer"]), s)
        for k in Api.cfgKeys { s[k == "type" ? "ptype" : k] = c[k] }
        for k in ["ptype", "paper", "nup", "sides", "tile", "overlap"] { if let v = given[k] { s[k] = v } }   // usato dall'autotest
        return s
    }

    // MARK: File

    func addFile(_ url: URL, name: String? = nil) -> [String: Any] {
        return pdfQueue.sync {
            guard url.pathExtension.lowercased() == "pdf" else { return ["error": "\(url.lastPathComponent): non è un PDF"] }
            let rep = PDFRepair.repairIfNeeded(url)
            guard let f = LoadedPDF(url: rep?.url ?? url) else { return ["error": "\(url.lastPathComponent): PDF non leggibile"] }
            if rep != nil { f.origin = url; f.name = url.deletingPathExtension().lastPathComponent }
            if let n = name { f.name = n }
            files[f.id] = f
            var checks = Checks.check(f)
            if let r = rep {
                checks.insert(["page": 0, "level": "warn",
                               "text": "PDF di AutoCAD con \(r.count) campiture trasparenti: appiattite sul bianco e messe sotto le linee, altrimenti in stampa escono nere"], at: 0)
            }
            return ["id": f.id, "name": f.name, "path": url.path, "pages": f.pages.map { [$0.w, $0.h, $0.fmt] as [Any] },
                    "checks": checks]
        }
    }

    func thumbnail(id: String, page: Int, size: CGFloat = 360) -> Data? {
        return pdfQueue.sync {
            guard let f = files[id] else { return nil }
            return Thumbs.png(f, page: page - 1, size: size)
        }
    }

    // MARK: HP-GL/2 e altri file da mandare così come sono al plotter

    static let rawExtensions: Set<String> = ["plt", "hpgl", "hpg", "hgl", "hp2", "prn"]
    private(set) var rawFiles: [String: URL] = [:]

    func addRaw(_ url: URL) -> [String: Any] {
        let id = "raw" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(9)).lowercased()
        rawFiles[id] = url
        let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        return ["id": id, "name": url.lastPathComponent, "size": size]
    }

    func printRaw(_ id: String, printer: String, copies: Int) throws -> [String: Any] {
        guard let u = rawFiles[id] else { throw LayoutError(message: "file non più disponibile") }
        guard !printer.isEmpty else { throw LayoutError(message: "scegli la stampante") }
        let r = PrintSys.run("/usr/bin/lp", ["-d", printer, "-n", String(max(1, copies)), "-o", "raw", "-t", u.lastPathComponent, u.path])
        var ids: [String] = []
        if let m = r.out.range(of: "request id is ([^ ]+)", options: .regularExpression) {
            ids.append(String(r.out[m].dropFirst("request id is ".count)))
        }
        return ["log": (r.code == 0 ? "OK      " : "ERRORE  ") + u.lastPathComponent + " (HP-GL/2 diretto) — " + r.out,
                "ids": ids, "sheets": 1, "failed": r.code == 0 ? 0 : 1, "printer": printer, "ok": r.code == 0]
    }

    func refs(_ items: [[String: Any]], _ st: [String: Any]) throws -> ([String: Ref], [Piece]) {
        let fogli = dstr(st["ptype"]) == "fogli"
        var refs: [String: Ref] = [:], pieces: [Piece] = []
        for (n, it) in items.enumerated() {
            guard let f = files[dstr(it["file"])] else { throw LayoutError(message: "file non più disponibile: ricaricalo") }
            let idx = Int(dnum(it["page"], 1)) - 1
            guard idx >= 0 && idx < f.pages.count else { continue }
            let pg = f.pages[idx]
            let scale = dstr(it["scale"], "100")
            let urot = ((Int(dnum(it["rot"])) % 360) + 360) % 360
            let mh = dbool(it["mh"]), mv = dbool(it["mv"])
            // porzione da stampare (mm dalla pagina, origine in alto a sinistra)
            var crop: CGRect? = nil
            var cw = pg.w, ch = pg.h
            if let c = it["crop"] as? [Any], c.count == 4 {
                let r = CGRect(x: dnum(c[0]), y: dnum(c[1]), width: dnum(c[2]), height: dnum(c[3]))
                    .intersection(CGRect(x: 0, y: 0, width: pg.w, height: pg.h))
                if r.width > 1 && r.height > 1 { crop = r; cw = Double(r.width); ch = Double(r.height) }
            }
            var dets: [Detail] = []
            for d in (it["details"] as? [[String: Any]]) ?? [] {
                let dd = Detail(cx: dnum(d["cx"]), cy: dnum(d["cy"]), r: dnum(d["r"]), k: max(1, dnum(d["k"], 2)),
                                tx: dnum(d["tx"]), ty: dnum(d["ty"]))
                if dd.r > 0.5 { dets.append(dd) }
            }
            var e = Layout.effective(cw, ch, scale: scale, urot: urot)
            let nup = Int(dnum(st["nup"], 1))
            if fogli && nup > 1 {   // più pagine per foglio: ogni pagina ridotta alla sua casella
                let paper = dstr(st["paper"], "auto")
                let c = Layout.nupCell(paper == "auto" || paper.isEmpty ? "A4" : paper, nup, margin: dnum(st["sheet_margin"], 5))
                let k1 = min(c.w / e.bw, c.h / e.bh), k2 = min(c.w / e.bh, c.h / e.bw)
                let k = min(1, max(k1, k2))
                if k < 1 { e = (e.bw * k, e.bh * k, e.s * k, e.ox * k, e.oy * k) }
            } else if fogli && !dbool(st["tile"]) {   // riduce la tavola al foglio, se serve (con la piastrellatura no)
                let k = Layout.sheetPaper(e.bw, e.bh, paper: dstr(st["paper"], "auto"), margin: dnum(st["sheet_margin"], 5)).s
                if k < 1 { e = (e.bw * k, e.bh * k, e.s * k, e.ox * k, e.oy * k) }
            }
            var key = "\(f.id):\(idx):\(scale):\(urot):\(mh ? 1 : 0)\(mv ? 1 : 0)"
            if let c = crop { key += String(format: ":c%.1f,%.1f,%.1f,%.1f", c.minX, c.minY, c.width, c.height) }
            if !dets.isEmpty { key += ":d" + dets.map { String(format: "%.1f,%.1f,%.1f,%.2f,%.1f,%.1f", $0.cx, $0.cy, $0.r, $0.k, $0.tx, $0.ty) }.joined(separator: ";") }
            if dbool(it["fold"]) { key += ":f" }
            let raster = dbool(it["raster"])
            if raster { key += ":r" }
            func rect(_ v: Any?) -> CGRect? {
                guard let c = v as? [Any], c.count == 4 else { return nil }
                return CGRect(x: dnum(c[0]), y: dnum(c[1]), width: dnum(c[2]), height: dnum(c[3]))
            }
            let reg = rect(it["reg"])
            let zones = ((it["zones"] as? [Any]) ?? []).compactMap { rect($0) }
            let dscale = dnum(it["dscale"])
            var marks: [Mark] = []
            for m in (it["marks"] as? [[String: Any]]) ?? [] {
                let pts = ((m["p"] as? [Any]) ?? []).compactMap { v -> CGPoint? in
                    guard let a = v as? [Any], a.count == 2 else { return nil }
                    return CGPoint(x: dnum(a[0]), y: dnum(a[1]))
                }
                if !pts.isEmpty { marks.append(Mark(keep: dbool(m["k"]), width: max(0.5, dnum(m["w"], 10)), pts: pts, rect: dbool(m["r"]))) }
            }
            var clouds: [Cloud] = []
            for c in (it["clouds"] as? [[String: Any]]) ?? [] {
                if let r = rect(c["r"]) { clouds.append(Cloud(r: r, rev: dstr(c["rev"], "A"))) }
            }
            if !clouds.isEmpty { key += ":c" + clouds.map { "\($0.r.minX),\($0.r.minY),\($0.r.width),\($0.r.height),\($0.rev)" }.joined(separator: ";") }
            if !marks.isEmpty { key += ":m\(marks.count)-" + String(marks.map { "\($0.keep)\($0.width)\($0.pts.count)\($0.pts.first!.x)\($0.pts.last!.y)" }.joined().hashValue) }
            if let g = reg { key += ":g\(g.minX),\(g.minY),\(g.width),\(g.height)" }
            if !zones.isEmpty { key += ":z" + zones.map { "\($0.minX),\($0.minY),\($0.width),\($0.height)" }.joined(separator: ";") }
            if dscale > 0 { key += ":d\(dscale)" }
            var adj: [Double] = []
            if let a = it["adj"] as? [Any], a.count >= 2 {
                adj = a.map { dnum($0) }
                if abs(adj[0]) < 0.001 && abs(adj[1] - 1) < 0.001 && (adj.count < 3 || abs(adj[2] - 1) < 0.001) { adj = [] }
                else { key += ":a" + adj.map { String(format: "%.3f", $0) }.joined(separator: ",") }
            }
            key += ":n\(n)"
            refs[key] = Ref(file: f, page: idx, w: cw, h: ch, fmt: crop == nil ? pg.fmt : "porzione", urot: urot, mh: mh, mv: mv,
                            bw: e.bw, bh: e.bh, s: e.s, ox: e.ox, oy: e.oy, scale: scale, pw: pg.w, ph: pg.h,
                            crop: crop, details: dets, fold: dbool(it["fold"]), number: "TAV. \(n + 1)/\(items.count)", adj: adj, raster: raster, reg: reg, zones: zones, dscale: dscale, marks: marks, clouds: clouds)
            pieces.append(Piece(ref: key, bw: e.bw, bh: e.bh, copies: max(1, Int(dnum(it["copies"], 1))),
                                name: "\(f.name) p.\(idx + 1)"))
        }
        return (refs, pieces)
    }

    /// Divide le tavole per stampante: scelta sulla tavola, instradamento automatico per formato, oppure quella generale.
    func splitByPrinter(_ data: [String: Any]) -> [(String, [[String: Any]])] {
        let s = settings()
        let given = (data["settings"] as? [String: Any]) ?? [:]
        let main = dstr(given["printer"] ?? s["printer"])
        let route = dbool(given["route"] ?? s["route"])
        let rbig = dstr(s["route_big"]), ra3 = dstr(s["route_a3"]), ra4 = dstr(s["route_a4"])
        var order: [String] = [], groups: [String: [[String: Any]]] = [:]
        for it in (data["items"] as? [[String: Any]]) ?? [] {
            var p = dstr(it["printer"])
            if p.isEmpty && route {
                let sz: (Double, Double)? = pdfQueue.sync {
                    guard let f = self.files[dstr(it["file"])] else { return nil }
                    let idx = Int(dnum(it["page"], 1)) - 1
                    guard idx >= 0 && idx < f.pages.count else { return nil }
                    var w = f.pages[idx].w, h = f.pages[idx].h
                    if let c = it["crop"] as? [Any], c.count == 4 { w = dnum(c[2]); h = dnum(c[3]) }
                    let e = Layout.effective(w, h, scale: dstr(it["scale"], "100"), urot: Int(dnum(it["rot"])))
                    return (e.bw, e.bh)
                }
                if let (bw, bh) = sz {
                    let a = min(bw, bh), b = max(bw, bh)
                    if a <= 213 && b <= 300 && !ra4.isEmpty { p = ra4 }
                    else if a <= 300 && b <= 423 && !ra3.isEmpty { p = ra3 }
                    else if !rbig.isEmpty { p = rbig }
                }
            }
            if p.isEmpty { p = main }
            let q = dstr(it["quality"])
            if !q.isEmpty { p += "|q=" + q }
            if groups[p] == nil { order.append(p); groups[p] = [] }
            groups[p]!.append(it)
        }
        if order.isEmpty { return [(main, [])] }
        return order.map { ($0, groups[$0]!) }
    }

    /// "stampante|q=5" -> stampante e qualità del gruppo
    func splitKey(_ k: String) -> (String, String) {
        guard let r = k.range(of: "|q=") else { return (k, "") }
        return (String(k[..<r.lowerBound]), String(k[r.upperBound...]))
    }

    /// Fogli disposti a mano (trascinati nell'anteprima) oppure impaginazione automatica.
    func sheetsFor(_ pieces: [Piece], _ refs: [String: Ref], _ st: [String: Any], _ data: [String: Any]) throws -> [Sheet] {
        var out = try sheetsForRaw(pieces, refs, st, data)
        // taglio attivo: ogni fila di tavole diventa un foglio a sé, così il plotter taglia tra una fila e l'altra
        // (le tavole affiancate nella stessa fila restano da tagliare a mano: il plotter taglia solo di traverso)
        let wantCut = st["cut"] == nil ? true : dbool(st["cut"])
        if wantCut && dstr(st["ptype"]) != "fogli" && (data["manual"] as? [[String: Any]] ?? []).isEmpty {
            let m = dnum(st["margin"], 5)
            var split: [Sheet] = []
            for sh in out {
                guard sh.paper.isEmpty, sh.places.count > 1, sh.places.allSatisfy({ $0.tile.isEmpty }) else { split.append(sh); continue }
                // file: gruppi di tavole che si sovrappongono in verticale
                let ps = sh.places.sorted { $0.y < $1.y }
                var rows: [[Place]] = []
                var bottom = -1.0
                for p in ps {
                    if rows.isEmpty || p.y >= bottom - 0.01 { rows.append([p]); bottom = p.y + p.h }
                    else { rows[rows.count - 1].append(p); bottom = max(bottom, p.y + p.h) }
                }
                if rows.count == 1 { split.append(sh); continue }
                for r in rows {
                    let top = r.map { $0.y }.min()!, bot = r.map { $0.y + $0.h }.max()!
                    let moved = r.map { p -> Place in var q = p; q.y = p.y - top + m; return q }
                    split.append(Sheet(across: sh.across, length: bot - top + 2 * m, copies: sh.copies, places: moved, paper: ""))
                }
            }
            out = split
        }
        // striscia di controllo scala: 14 mm in più in fondo ai fogli del rotolo
        if dbool(st["scaleguard"]) && dstr(st["ptype"]) != "fogli" {
            for i in out.indices where out[i].paper.isEmpty { out[i].length += 14 }
        }
        return out
    }

    func sheetsForRaw(_ pieces: [Piece], _ refs: [String: Ref], _ st: [String: Any], _ data: [String: Any]) throws -> [Sheet] {
        let pr = dstr(st["printer"])
        let man = ((data["manual"] as? [[String: Any]]) ?? []).filter { dstr($0["printer"]) == pr }
        if man.isEmpty { return try Layout.layout(pieces, st) }
        var out: [Sheet] = []
        for m in man {
            var places: [Place] = []
            for p in (m["places"] as? [[String: Any]]) ?? [] {
                let key = dstr(p["ref"])
                guard let r = refs[key] else { throw LayoutError(message: "la disposizione a mano non corrisponde più alle tavole: rifalla") }
                let rot = dbool(p["rot"])
                places.append(Place(ref: key, x: dnum(p["x"]), y: dnum(p["y"]), w: rot ? r.bh : r.bw, h: rot ? r.bw : r.bh, rot: rot))
            }
            if places.isEmpty { continue }
            out.append(Sheet(across: dnum(m["across"]), length: dnum(m["length"]), copies: max(1, Int(dnum(m["copies"], 1))),
                             places: places, paper: dstr(m["paper"])))
        }
        return out
    }

    func mergeSummary(_ s: [[String: Any]]) -> [String: Any] {
        if s.count == 1 { return s[0] }
        var metri = 0.0, mqc = 0.0, mqt = 0.0, costo = 0.0, fogli = 0
        for x in s {
            metri += dnum(x["metri"]); mqc += dnum(x["mq_carta"]); mqt += dnum(x["mq_tavole"]); costo += dnum(x["costo"])
            fogli += Int(dnum(x["fogli"]))
        }
        return ["ptype": "misto", "metri": r2(metri), "fogli": fogli, "mq_carta": r2(mqc), "mq_tavole": r2(mqt),
                "resa": mqc > 0 ? Int((100 * mqt / mqc).rounded()) : 0, "costo": r2(costo), "stampanti": s.count]
    }

    private func summary(_ sheets: [Sheet], _ refs: [String: Ref], _ st: [String: Any]) -> [String: Any] {
        if dstr(st["ptype"]) == "fogli" {
            var used = 0.0, paper = 0.0, n = 0
            for s in sheets {
                n += s.copies
                paper += s.across * s.length * Double(s.copies) / 1e6
                for p in s.places { if let r = refs[p.ref] { used += r.bw * r.bh * Double(s.copies) / 1e6 } }
            }
            return ["ptype": "fogli", "fogli": n, "metri": 0, "mq_tavole": r2(used), "mq_carta": r2(paper),
                    "resa": paper > 0 ? Int((100 * used / paper).rounded()) : 0,
                    "costo": r2(dnum(st["costo_foglio"]) > 0 ? Double(n) * dnum(st["costo_foglio"]) : paper * dnum(st["costo_mq"]))]
        }
        let roll = dnum(st["roll_width"], 914)
        let metri = sheets.reduce(0.0) { $0 + $1.length * Double($1.copies) } / 1000
        var used = 0.0
        for s in sheets { for p in s.places { if let r = refs[p.ref] { used += r.bw * r.bh * Double(s.copies) } } }
        used /= 1e6
        let paper = sheets.reduce(0.0) { $0 + $1.length * roll * Double($1.copies) } / 1e6
        return ["metri": r2(metri), "mq_tavole": r2(used), "mq_carta": r2(paper),
                "resa": paper > 0 ? Int((100 * used / paper).rounded()) : 0,
                "costo": r2(paper * dnum(st["costo_mq"]))]
    }

    // MARK: Router

    /// Gestisce una richiesta dell'interfaccia. Gira su una coda di lavoro (non sul main thread).
    func handle(_ fullPath: String, _ data: [String: Any]) throws -> Any {
        let comps = URLComponents(string: fullPath)
        let path = comps?.path ?? fullPath
        var q: [String: String] = [:]
        for i in comps?.queryItems ?? [] { q[i.name] = i.value ?? "" }

        switch path {
        case "/api/init":
            var s = settings()
            let ps = PrintSys.printers()
            if dstr(s["printer"]).isEmpty, let t = ps.first(where: { $0.range(of: "t6|designjet", options: [.regularExpression, .caseInsensitive]) != nil }) {
                s = saveSettings(["printer": t])
            }
            var types: [String: Any] = [:]
            for p in ps { types[p] = printerCfg(p, s) }
            return ["printers": ps, "settings": s, "version": Api.version, "log": logURL.path, "pcfg": types]

        case "/api/printercfg":
            let s = settings()
            let p = dstr(data["printer"])
            var all = (s["printers_cfg"] as? [String: Any]) ?? [:]
            var c = printerCfg(p, s)
            for (k, v) in (data["values"] as? [String: Any]) ?? [:] where Api.cfgKeys.contains(k) { c[k] = v }
            all[p] = c
            saveSettings(["printers_cfg": all])
            return c

        case "/api/settings":
            let r = saveSettings(data)
            if data["baricon"] != nil { DispatchQueue.main.async { NotificationCenter.default.post(name: Notification.Name("PrintPlusIcon"), object: nil) } }
            return r

        case "/api/preset":
            var pr = (settings()["presets"] as? [String: Any]) ?? [:]
            let name = dstr(data["name"])
            if dbool(data["delete"]) {
                pr.removeValue(forKey: name)
            } else {
                let vals = (data["values"] as? [String: Any]) ?? [:]
                var p: [String: Any] = [:]
                for k in Api.presetKeys { if let v = vals[k] { p[k] = v } }
                pr[name] = p
            }
            return saveSettings(["presets": pr])

        case "/api/layout":
            var allSheets: [[String: Any]] = [], sums: [[String: Any]] = []
            for (key, its) in splitByPrinter(data) {
                let (pr, q) = splitKey(key)
                var d = data
                var sts = (data["settings"] as? [String: Any]) ?? [:]
                sts["printer"] = pr
                if !q.isEmpty { sts["quality"] = q }
                d["settings"] = sts
                d["items"] = its
                let st = merged(d)
                let part: ([[String: Any]], [String: Any]) = try pdfQueue.sync {
                    let (refs, pieces) = try self.refs(its, st)
                    let sheets = try self.sheetsFor(pieces, refs, st, d)
                    let out: [[String: Any]] = sheets.map { sh in
                        ["across": sh.across, "length": sh.length, "copies": sh.copies, "paper": sh.paper,
                         "color": self.sheetColor(sh, refs, st), "printer": pr, "ptype": dstr(st["ptype"]),
                         "places": sh.places.map { p -> [String: Any] in
                            let r = refs[p.ref]!
                            var o: [String: Any] = ["x": p.x, "y": p.y, "w": p.w, "h": p.h, "rot": p.rot, "file": r.file.id,
                                    "page": r.page + 1, "name": r.file.name, "fmt": r.fmt, "urot": r.urot, "mh": r.mh, "mv": r.mv,
                                    "tile": p.tile, "ref": p.ref]
                            if let c = p.clip { o["clip"] = [c.minX, c.minY, c.width, c.height] }
                            if let c = r.crop { o["crop"] = [c.minX, c.minY, c.width, c.height]; o["pw"] = r.pw; o["ph"] = r.ph }
                            return o
                         }]
                    }
                    return (out, self.summary(sheets, refs, st))
                }
                allSheets += part.0
                var sm = part.1; sm["printer"] = pr
                sums.append(sm)
            }
            return ["sheets": allSheets, "summary": mergeSummary(sums), "groups": sums.count]

        case "/api/render":
            // anteprima reale del foglio n (composto come in stampa)
            let want = Int(dnum(data["sheet"]))
            var idx = 0
            for (key, its) in splitByPrinter(data) {
                let (pr, q) = splitKey(key)
                var d = data, sts = (data["settings"] as? [String: Any]) ?? [:]
                sts["printer"] = pr; if !q.isEmpty { sts["quality"] = q }
                d["settings"] = sts; d["items"] = its
                let st = merged(d)
                let found: String? = try pdfQueue.sync {
                    let (refs, pieces) = try self.refs(its, st)
                    let sheets = try self.sheetsFor(pieces, refs, st, d)
                    if want < idx + sheets.count {
                        let url = self.outDir.appendingPathComponent("anteprima_\(want).pdf")
                        try Composer.build([sheets[want - idx]], refs: refs, st: st, to: url, label: dstr(data["commessa"]))
                        return Extra.png(fromPDF: url, maxPx: CGFloat(dnum(data["px"], 1600)))
                    }
                    idx += sheets.count
                    return nil
                }
                if let f = found { return ["img": f] }
            }
            throw LayoutError(message: "foglio non trovato")

        case "/api/variants":
            let fid = dstr(data["file"])
            let url = outDir.appendingPathComponent("varianti_\(stamp()).pdf")
            let list: [[Double]] = try pdfQueue.sync {
                guard let f = self.files[fid] else { throw LayoutError(message: "file non più disponibile") }
                var crop: CGRect? = nil
                if let c = data["crop"] as? [Any], c.count == 4 { crop = CGRect(x: dnum(c[0]), y: dnum(c[1]), width: dnum(c[2]), height: dnum(c[3])) }
                return try Extra.variants(f, page: Int(dnum(data["page"], 1)) - 1, crop: crop, format: dstr(data["format"], "A3"), to: url)
            }
            var r = addFile(url, name: "Prova varianti.pdf"); r["variants"] = list
            return r

        case "/api/binding":
            let url = outDir.appendingPathComponent("fascicolo_\(stamp()).pdf")
            let n: Int = try pdfQueue.sync {
                var pages: [(LoadedPDF, Int, CGRect?)] = []
                for it in (data["items"] as? [[String: Any]]) ?? [] {
                    guard let f = self.files[dstr(it["file"])] else { continue }
                    var crop: CGRect? = nil
                    if let c = it["crop"] as? [Any], c.count == 4 { crop = CGRect(x: dnum(c[0]), y: dnum(c[1]), width: dnum(c[2]), height: dnum(c[3])) }
                    pages.append((f, Int(dnum(it["page"], 1)) - 1, crop))
                }
                var o = (data["options"] as? [String: Any]) ?? [:]
                if dstr(o["logo"]).isEmpty { o["logo"] = settings()["logo"] }
                return try Extra.binding(pages, o: o, to: url)
            }
            var r = addFile(url, name: dbool((data["options"] as? [String: Any])?["booklet"]) ? "Libretto.pdf" : "Fascicolo.pdf"); r["n"] = n
            return r

        case "/api/smartproof":
            let items = (data["items"] as? [[String: Any]]) ?? []
            guard let first = items.first else { throw LayoutError(message: "nessuna tavola") }
            let st = merged(data)
            let url = outDir.appendingPathComponent("prova_A4_\(stamp()).pdf")
            let (zones, name): ([[String: Any]], String) = try pdfQueue.sync {
                let (refs, _) = try self.refs([first], st)
                guard let r = refs.values.first else { throw LayoutError(message: "tavola non trovata") }
                return (try SmartProof.build(r, to: url), "Prova A4 – \(r.file.name) p.\(r.page + 1).pdf")
            }
            var r = addFile(url, name: name); r["zones"] = zones
            return r

        case "/api/magic":
            let url = outDir.appendingPathComponent("magic_\(stamp()).pdf")
            let n: Int = try pdfQueue.sync {
                var els: [Magic.El] = []
                for it in (data["items"] as? [[String: Any]]) ?? [] {
                    guard let f = self.files[dstr(it["file"])] else { continue }
                    let idx = Int(dnum(it["page"], 1)) - 1
                    guard let p = f.doc.page(at: idx), idx < f.pages.count else { continue }
                    var crop: CGRect? = nil
                    if let c = it["crop"] as? [Any], c.count == 4 { crop = CGRect(x: dnum(c[0]), y: dnum(c[1]), width: dnum(c[2]), height: dnum(c[3])) }
                    let w = crop.map { Double($0.width) } ?? f.pages[idx].w, h = crop.map { Double($0.height) } ?? f.pages[idx].h
                    els.append(Magic.El(page: p, crop: crop, aspect: w / max(1, h), colour: Thumbs.isColor(f, page: idx), name: f.name))
                }
                let o = (data["options"] as? [String: Any]) ?? [:]
                return try Magic.build(els, format: dstr(o["format"], "A1"), landscape: dstr(o["orient"], "orizzontale") != "verticale",
                                       title: dstr(o["title"]), project: dstr(o["project"]), logo: dstr(o["logo"], dstr(settings()["logo"], "Logo-signorotto")), to: url)
            }
            var r = addFile(url, name: "Magic Layout.pdf"); r["n"] = n
            return r

        case "/api/prices":
            var out: [String: Any] = [:]
            let files = Set(((data["items"] as? [[String: Any]]) ?? []).map { dstr($0["file"]) })
            pdfQueue.sync {
                for id in files {
                    guard let f = self.files[id] else { continue }
                    let found = Prices.find(f, alsoPercent: dbool(data["percent"]))
                    out[id] = Dictionary(uniqueKeysWithValues: found.map { ("\($0.key)", $0.value) })
                }
            }
            return ["found": out]

        case "/api/layers":
            guard let f = files[dstr(data["file"])] else { throw LayoutError(message: "file non trovato") }
            return ["layers": Layers.list(f.url)]

        case "/api/layers_set":
            let id = dstr(data["file"])
            guard let f = files[id] else { throw LayoutError(message: "file non trovato") }
            let off = Set(((data["off"] as? [Any]) ?? []).map { Int(dnum($0)) })
            guard let nu = Layers.apply(f.url, off: off) else { throw LayoutError(message: "non riesco a cambiare i livelli di questo PDF (struttura compressa)") }
            var r = addFile(nu, name: f.name)
            if let nf = files[dstr(r["id"])] { nf.origin = f.origin ?? f.url }
            r["layers"] = Layers.list(nu)
            return r

        case "/api/xray":
            return pdfQueue.sync { () -> [String: Any] in
                guard let f = self.files[dstr(data["file"])], let p = f.doc.page(at: Int(dnum(data["page"], 1)) - 1) else { return ["error": "pagina non trovata"] }
                return XRay.scan(p)
            }

        case "/api/origami":
            let m = dstr(data["model"], "gru")
            let url = outDir.appendingPathComponent("origami_\(m)_\(stamp()).pdf")
            try Extra.origamiPDF(m, paper: dstr(data["paper"], "A4"), to: url)
            let r = addFile(url, name: "Origami " + m + ".pdf")
            return r

        case "/api/print", "/api/export":
            return try job(data, export: path == "/api/export")

        case "/api/testorient":
            let st = merged(data)
            guard !dstr(st["printer"]).isEmpty else { throw LayoutError(message: "seleziona la coda della stampante") }
            let pdf = outDir.appendingPathComponent("prova_orientamento_\(stamp()).pdf")
            try Composer.testSheet(to: pdf, margin: dnum(st["margin"], 5))
            let args = PrintSys.lpArgs(st, pdf: pdf, across: 420, length: 297, copies: 1)
            if dbool(st["dry_run"]) { return ["log": "[PROVA] " + PrintSys.shellLine(args)] }
            let r = PrintSys.run("/usr/bin/lp", args)
            return ["log": (r.code == 0 ? "OK  " : "ERRORE  ") + "foglio di prova 420 × 297 mm — " + r.out.trimmingCharacters(in: .whitespacesAndNewlines),
                    "ok": r.code == 0]

        case "/api/status":
            let s = settings()
            let pr = q["p"] ?? dstr(s["printer"])
            var host = dstr(printerCfg(pr, s)["printer_host"]).trimmingCharacters(in: .whitespaces)
            if host.isEmpty { host = PrintSys.guessHost(pr) }
            var res: [String: Any] = ["queue": PrintSys.queue(pr), "host": host]
            do { res["ipp"] = try IPP.status(host: host) } catch let e as LayoutError { res["ipp_error"] = e.message }
            DispatchQueue.main.async { self.lastStatus = res }
            return res

        case "/api/status_all":
            // Stato di tutte le stampanti installate, letto in parallelo (timeout breve): un riquadro per stampante.
            let s = settings()
            let list = PrintSys.printers()
            var out = [[String: Any]](repeating: [:], count: list.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: list.count) { i in
                let pr = list[i]
                var host = dstr(printerCfg(pr, s)["printer_host"]).trimmingCharacters(in: .whitespaces)
                if host.isEmpty { host = PrintSys.guessHost(pr) }
                let cfg = printerCfg(pr, s)
                var r: [String: Any] = ["printer": pr, "host": host, "jobs": PrintSys.queue(pr).count,
                                        "type": dstr(cfg["type"], "rotolo")]
                do { r["ipp"] = try IPP.status(host: host, timeout: 2.5) } catch let e as LayoutError { r["ipp_error"] = e.message } catch {}
                lock.lock(); out[i] = r; lock.unlock()
            }
            return ["printers": out]

        case "/api/driver":
            let pr = q["p"] ?? dstr(settings()["printer"])
            return ["options": PrintSys.driverOptions(pr), "values": printerCfg(pr, settings())["driver"] ?? [String: Any]()]

        case "/api/options":
            return PrintSys.options(q["p"] ?? "")

        case "/api/registro":
            return readLog()

        case "/api/archive":
            return archiveList()

        case "/api/rawprint":
            return try printRaw(dstr(data["id"]), printer: dstr(data["printer"]), copies: Int(dnum(data["copies"], 1)))

        case "/api/reprint":
            return try reprint(dstr(data["id"]), printer: dstr(data["printer"]))

        case "/api/archive_delete":
            let id = dstr(data["id"])
            guard id.range(of: "^[A-Za-z0-9_\\-]+$", options: .regularExpression) != nil else { throw LayoutError(message: "lavoro non valido") }
            try? fm.removeItem(at: archiveDir.appendingPathComponent(id))
            return ["ok": true]

        case "/api/jobs":   // avanzamento dei lavori inviati + problemi della stampante
            let s = settings()
            let pr = dstr(data["printer"])
            let ids = ((data["ids"] as? [Any]) ?? []).map { dstr($0) }
            let queued = Set(PrintSys.queue(pr).map { dstr($0["id"]) })
            let pending = ids.filter { queued.contains($0) }
            let qs = PrintSys.queueState(pr)
            var problems: [[String: Any]] = []
            if !qs.enabled {
                problems.append(["text": "La coda della stampante è in pausa" + (qs.message.isEmpty ? "" : ": " + qs.message), "error": true, "resume": true])
            }
            var host = dstr(printerCfg(pr, s)["printer_host"]).trimmingCharacters(in: .whitespaces)
            if host.isEmpty { host = PrintSys.guessHost(pr) }
            if !host.isEmpty, let ipp = try? IPP.status(host: host, timeout: 2, quick: true) {
                for r in (ipp["reasons"] as? [String]) ?? [] {
                    if let t = PrintSys.reasonText(r) { problems.append(["text": t.text, "error": t.error]) }
                }
                for a in (ipp["alerts"] as? [String]) ?? [] where !a.isEmpty { problems.append(["text": a, "error": false]) }
            } else if qs.enabled && !qs.message.isEmpty && !pending.isEmpty {
                problems.append(["text": qs.message, "error": false])
            }
            return ["pending": pending, "done": ids.count - pending.count, "total": ids.count,
                    "printing": qs.printing, "problems": problems]

        case "/api/resume":
            let r = PrintSys.resume(dstr(data["printer"]))
            return ["ok": r.0, "out": r.1]

        case "/api/cancel":
            let id = dstr(data["id"])
            guard id.range(of: "^[\\w.\\-]+-\\d+$", options: .regularExpression) != nil else {
                throw LayoutError(message: "id lavoro non valido")
            }
            return ["out": PrintSys.cancel(id)]

        default:
            throw LayoutError(message: "richiesta sconosciuta: \(path)")
        }
    }

    func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    /// Stampa o esporta. Per l'esportazione restituisce il percorso del PDF da salvare.
    /// Stampa o esporta, divisa per stampante (una tavola può andare al plotter, un'altra alla Epson…).
    func job(_ data: [String: Any], export: Bool,
             progress: ((Int, Int, String) -> Void)? = nil) throws -> [String: Any] {
        let groups = splitByPrinter(data)
        var results: [[String: Any]] = []
        for (gi, (key, its)) in groups.enumerated() {
            let (pr, q) = splitKey(key)
            var d = data
            var sts = (data["settings"] as? [String: Any]) ?? [:]
            sts["printer"] = pr
            if !q.isEmpty { sts["quality"] = q }
            d["settings"] = sts
            d["items"] = its
            let pg: ((Int, Int, String) -> Void)? = progress.map { p in
                { i, n, m in p(gi * 100 + i * 100 / max(1, n), groups.count * 100, groups.count > 1 ? "\(pr): \(m)" : m) }
            }
            results.append(try jobOne(d, export: export, progress: pg))
        }
        if results.count == 1 { return results[0] }
        if export {
            // un solo PDF con tutti i fogli
            let out = PDFDocument()
            for r in results {
                if let doc = PDFDocument(url: URL(fileURLWithPath: dstr(r["path"]))) {
                    for i in 0..<doc.pageCount { if let p = doc.page(at: i) { out.insert(p, at: out.pageCount) } }
                }
            }
            let url = outDir.appendingPathComponent("stampa_\(stamp())_tutte.pdf")
            out.write(to: url)
            return ["path": url.path, "name": url.lastPathComponent, "n": out.pageCount]
        }
        var ids: [String] = [], logs: [String] = [], jobs: [[String: Any]] = [], sheets = 0, failed = 0, ok = true
        for r in results {
            ids += (r["ids"] as? [String]) ?? []
            logs.append("== " + dstr(r["printer"]) + " ==\n" + dstr(r["log"]))
            jobs.append(["printer": dstr(r["printer"]), "ids": (r["ids"] as? [String]) ?? []])
            sheets += Int(dnum(r["sheets"])); failed += Int(dnum(r["failed"])); ok = ok && dbool(r["ok"])
        }
        return ["log": logs.joined(separator: "\n\n"), "ids": ids, "jobs": jobs, "sheets": sheets, "failed": failed,
                "ok": ok, "printer": groups.map { splitKey($0.0).0 }.joined(separator: ", "),
                "summary": mergeSummary(results.map { ($0["summary"] as? [String: Any]) ?? [:] })]
    }

    func jobOne(_ data: [String: Any], export: Bool,
                progress: ((Int, Int, String) -> Void)? = nil) throws -> [String: Any] {
        let st = merged(data)
        let commessa = dstr(data["commessa"]).trimmingCharacters(in: .whitespaces)
        let now = Date()
        let df = DateFormatter(); df.dateFormat = "dd/MM/yyyy HH:mm"
        let label = [commessa, df.string(from: now)].filter { !$0.isEmpty }.joined(separator: " · ")
        var safe = commessa.replacingOccurrences(of: "[^A-Za-z0-9\\-]+", with: "_", options: .regularExpression)
        if safe.isEmpty { safe = "stampa" }
        safe = String(safe.prefix(40))
        let st0 = stamp()

        let (refs, pieces, sheets): ([String: Ref], [Piece], [Sheet]) = try pdfQueue.sync {
            let (r, p) = try self.refs((data["items"] as? [[String: Any]]) ?? [], st)
            let sh = try self.sheetsFor(p, r, st, data)
            return (r, p, sh)
        }
        _ = pieces

        if export {
            let url = outDir.appendingPathComponent("\(safe)_\(st0).pdf")
            try pdfQueue.sync { try Composer.build(sheets, refs: refs, st: st, to: url, label: label) }
            return ["path": url.path, "name": url.lastPathComponent, "n": sheets.count]
        }
        guard !dstr(st["printer"]).isEmpty else { throw LayoutError(message: "seleziona la coda della stampante") }

        var lines: [String] = [], rows: [[String]] = [], ids: [String] = []
        var archJobs: [[String: Any]] = [], archPDFs: [URL] = []
        let roll = dnum(st["roll_width"], 914), cmq = dnum(st["costo_mq"]), cfo = dnum(st["costo_foglio"])
        let lf = DateFormatter(); lf.dateFormat = "yyyy-MM-dd HH:mm"
        // Lavori: sul rotolo un lavoro per foglio; sulle stampanti a fogli un solo lavoro per formato di carta
        // (serve per fronte-retro e copie fascicolate).
        struct Job { var orig: [Sheet]; var pages: [Sheet]; var copies: Int; var paper: String; var color: String }
        var jobs: [Job] = []
        let colors: [String] = pdfQueue.sync { sheets.map { self.sheetColor($0, refs, st) } }
        if dstr(st["ptype"]) == "fogli" {
            for (k, sh) in sheets.enumerated() {
                if let last = jobs.last, last.paper == sh.paper, last.color == colors[k] { jobs[jobs.count - 1].orig.append(sh) }
                else { jobs.append(Job(orig: [sh], pages: [], copies: 1, paper: sh.paper, color: colors[k])) }
            }
            for k in jobs.indices {
                let cs = Set(jobs[k].orig.map { $0.copies })
                if cs.count == 1 {
                    jobs[k].copies = cs.first!
                    jobs[k].pages = jobs[k].orig
                } else {
                    jobs[k].pages = jobs[k].orig.flatMap { sh in Array(repeating: sh, count: max(1, sh.copies)) }
                }
            }
        } else {
            jobs = sheets.enumerated().map { Job(orig: [$0.element], pages: [$0.element], copies: $0.element.copies, paper: "", color: colors[$0.offset]) }
        }

        for (i, jb) in jobs.enumerated() {
            let pdf = outDir.appendingPathComponent(String(format: "%@_%@_%02d.pdf", safe, st0, i + 1))
            progress?(i, jobs.count, "Preparazione \(jobs.count > 1 ? "del lavoro \(i + 1) di \(jobs.count)" : "della stampa")…")
            try pdfQueue.sync { try Composer.build(jb.pages, refs: refs, st: st, to: pdf, label: label) }
            let first = jb.pages[0]
            var stj = st
            stj["color"] = jb.color
            let args = PrintSys.lpArgs(stj, pdf: pdf, across: first.across, length: first.length, copies: jb.copies, paper: jb.paper)
            let n = jb.orig.reduce(0) { $0 + $1.places.count }
            let desc: String
            if jb.paper.isEmpty {
                desc = "Foglio \(i + 1): \(Int(first.across.rounded())) × \(Int(first.length.rounded())) mm, \(n) tavol\(n == 1 ? "a" : "e"), \(jb.copies) cop\(jb.copies == 1 ? "ia" : "ie")"
            } else {
                desc = "Lavoro \(i + 1): \(jb.pages.count) fogli \(jb.paper), \(n) pagin\(n == 1 ? "a" : "e"), \(jb.copies) cop\(jb.copies == 1 ? "ia" : "ie")"
                    + (jb.copies > 1 ? " fascicolate" : "")
            }
            if dbool(st["dry_run"]) {
                lines.append("[PROVA] " + desc + "\n   " + PrintSys.shellLine(args))
                continue
            }
            progress?(i, jobs.count, "Invio \(jobs.count > 1 ? "del lavoro \(i + 1) di \(jobs.count)" : "alla stampante")…")
            let r = PrintSys.run("/usr/bin/lp", args)
            let esito = r.code == 0 ? "ok" : "errore"
            if let m = r.out.range(of: "request id is ([^ ]+)", options: .regularExpression) {
                ids.append(String(r.out[m].dropFirst("request id is ".count)))
            }
            archJobs.append(["file": pdf.lastPathComponent, "args": Array(args.dropLast()), "desc": desc])
            archPDFs.append(pdf)
            lines.append((r.code == 0 ? "OK      " : "ERRORE  ") + desc + " — " + r.out.trimmingCharacters(in: .whitespacesAndNewlines))
            for sh in jb.orig {
                let n1 = sh.places.count
                let paper = (sh.paper.isEmpty ? sh.length * roll : sh.across * sh.length) / 1e6
                let share = 1.0 / Double(max(1, n1))
                let c = Double(jb.copies > 1 ? jb.copies : sh.copies)
                for p in sh.places {
                    guard let rf = refs[p.ref] else { continue }
                    let fmt = rf.s == 1 ? rf.fmt : String(format: "%@ (scala %.0f%%)", rf.fmt, rf.s * 100)
                    rows.append([lf.string(from: now), commessa, "\(rf.file.name) p.\(rf.page + 1)", fmt, String(Int(c)),
                                 jb.color, String(r3(rf.bw * rf.bh / 1e6 * c)), String(sh.paper.isEmpty ? r3(sh.length / 1000 * share * c) : 0),
                                 String(r3(paper * share * c)),
                                 String(r2(!sh.paper.isEmpty && cfo > 0 ? share * c * cfo : paper * share * c * cmq)), esito])
                }
            }
        }
        if !rows.isEmpty {
            appendLog(rows)
            lines.append("\nRegistro aggiornato: " + logURL.path)
            // archivio: stessi fogli e stesse opzioni, per la ristampa identica
            if rows.contains(where: { $0.last == "ok" }) && dnum(settings()["archive_days"], 60) != -1 {
                let names = sheets.flatMap { $0.places.compactMap { p -> String? in refs[p.ref].map { "\($0.file.name) p.\($0.page + 1)" } } }
                var uniq: [String] = []
                for n in names where !uniq.contains(n) { uniq.append(n) }
                let df = DateFormatter(); df.dateFormat = "dd/MM/yyyy HH:mm"
                let info: [String: Any] = ["date": df.string(from: now), "commessa": commessa, "printer": dstr(st["printer"]),
                                           "fogli": jobs.reduce(0) { $0 + $1.pages.count }, "tavole": uniq,
                                           "jobs": archJobs, "rows": rows, "summary": summary(sheets, refs, st)]
                archive(st0 + "_" + safe, info, pdfs: archPDFs)
            }
        }
        let ok = !rows.isEmpty && rows.allSatisfy { $0.last == "ok" }
        progress?(jobs.count, jobs.count, "Inviato")
        let failed = rows.filter { $0.last != "ok" }.count
        return ["log": lines.joined(separator: "\n"), "summary": summary(sheets, refs, st), "ok": ok,
                "ids": ids, "sheets": jobs.count, "failed": failed, "printer": dstr(st["printer"])]
    }

    // MARK: Registro CSV (stesso formato della versione precedente)

    private func csvField(_ s: String) -> String {
        if s.contains(";") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    func appendLog(_ rows: [[String]]) {
        var text = ""
        if !fm.fileExists(atPath: logURL.path) {
            text += "data;commessa;tavola;formato;copie;colore;mq_tavole;metri_rotolo;mq_carta;costo_eur;esito\r\n"
        }
        for r in rows { text += r.map(csvField).joined(separator: ";") + "\r\n" }
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); h.closeFile()
        } else {
            try? text.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    private func parseCSVLine(_ line: String) -> [String] {
        var out: [String] = [], cur = "", inQ = false
        var it = Array(line), i = 0
        while i < it.count {
            let ch = it[i]
            if inQ {
                if ch == "\"" {
                    if i + 1 < it.count && it[i + 1] == "\"" { cur.append("\""); i += 1 } else { inQ = false }
                } else { cur.append(ch) }
            } else if ch == "\"" { inQ = true }
            else if ch == ";" { out.append(cur); cur = "" }
            else { cur.append(ch) }
            i += 1
        }
        out.append(cur)
        it.removeAll()
        return out
    }

    func readLog() -> [[String: Any]] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard let head = lines.first else { return [] }
        let cols = parseCSVLine(head)
        func ix(_ n: String) -> Int? { return cols.firstIndex(of: n) }
        var agg: [String: [String: Any]] = [:]
        for l in lines.dropFirst() {
            let f = parseCSVLine(l)
            func v(_ n: String) -> String { if let i = ix(n), i < f.count { return f[i] }; return "" }
            guard v("esito") == "ok" else { continue }
            let k = v("commessa").isEmpty ? "(senza commessa)" : v("commessa")
            var a = agg[k] ?? ["commessa": k, "tavole": 0, "mq": 0.0, "metri": 0.0, "costo": 0.0, "ultima": ""]
            a["tavole"] = (a["tavole"] as! Int) + Int(dnum(v("copie")))
            a["mq"] = (a["mq"] as! Double) + dnum(v("mq_tavole"))
            a["metri"] = (a["metri"] as! Double) + dnum(v("metri_rotolo"))
            a["costo"] = (a["costo"] as! Double) + dnum(v("costo_eur"))
            a["ultima"] = max(a["ultima"] as! String, v("data"))
            agg[k] = a
        }
        return agg.values.sorted { ($0["ultima"] as! String) > ($1["ultima"] as! String) }.map { a in
            var b = a
            for k in ["mq", "metri", "costo"] { b[k] = r2(a[k] as! Double) }
            return b
        }
    }
}
