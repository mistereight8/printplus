import Foundation

/// Comandi del sistema di stampa (CUPS) e stato del plotter via IPP.
enum PrintSys {
    @discardableResult
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 60) -> (code: Int32, out: String) {
        let p = Process()
        p.launchPath = path
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
        } catch {
            return (127, "comando non disponibile: \(path)")
        }
        // chiude il processo se supera il tempo massimo (es. dns-sd, che non termina da solo)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    static func printers() -> [String] {
        let r = run("/usr/bin/lpstat", ["-e"])
        guard r.code == 0 else { return [] }
        return r.out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func options(_ printer: String) -> String {
        guard !printer.isEmpty else { return "" }
        return run("/usr/bin/lpoptions", ["-p", printer, "-l"]).out
    }

    static func queue(_ printer: String) -> [[String: Any]] {
        guard !printer.isEmpty else { return [] }
        let out = run("/usr/bin/lpstat", ["-o", printer]).out
        var jobs: [[String: Any]] = []
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if parts.count >= 3, parts[0].hasPrefix(printer + "-") {
                jobs.append(["id": parts[0], "user": parts[1], "size": parts[2],
                             "when": parts.dropFirst(3).joined(separator: " ")])
            }
        }
        return jobs
    }

    /// Stato della coda: abilitata/in pausa e messaggio del sistema di stampa.
    static func queueState(_ printer: String) -> (enabled: Bool, printing: Bool, message: String) {
        let out = run("/usr/bin/lpstat", ["-p", printer]).out
        let lines = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = lines.first ?? ""
        let enabled = !first.contains("disabled") && !first.contains("disabilitat")
        let printing = first.contains("printing") || first.contains("stampa")
        let msg = lines.dropFirst().filter { !$0.isEmpty && !$0.hasPrefix("Description") && !$0.hasPrefix("Alerts") }.joined(separator: " ")
        return (enabled, printing, msg)
    }

    static func resume(_ printer: String) -> (Bool, String) {
        let r = run("/usr/sbin/cupsenable", [printer])
        return (r.code == 0, r.out)
    }

    /// Motivi di blocco della stampante (IPP printer-state-reasons) in italiano. nil = solo informativo.
    static func reasonText(_ r: String) -> (text: String, error: Bool)? {
        if r.hasSuffix("-report") { return nil }   // solo informativo (es. media-empty-report con il rotolo caricato)
        let k = r.replacingOccurrences(of: "-error", with: "").replacingOccurrences(of: "-warning", with: "")
            .replacingOccurrences(of: "-report", with: "")
        let map: [String: (String, Bool)] = [
            "media-empty": ("Carta esaurita: carica la carta", true),
            "media-needed": ("Carica la carta richiesta", true),
            "media-jam": ("Carta inceppata", true),
            "media-low": ("Carta quasi finita", false),
            "door-open": ("Sportello aperto", true), "cover-open": ("Coperchio aperto", true),
            "input-tray-missing": ("Cassetto della carta mancante", true),
            "marker-supply-empty": ("Inchiostro esaurito", true),
            "marker-supply-low": ("Inchiostro in esaurimento", false),
            "toner-empty": ("Toner esaurito", true), "toner-low": ("Toner in esaurimento", false),
            "marker-waste-full": ("Serbatoio di manutenzione pieno", true),
            "offline": ("Stampante non in linea", true), "shutdown": ("Stampante spenta", true),
            "connecting-to-device": ("Collegamento alla stampante in corso…", false),
            "paused": ("Stampante in pausa", true), "stopped": ("Stampante ferma", true),
            "other": ("Errore della stampante: controlla il display", true),
        ]
        if let t = map[k] { return (t.0, t.1 && !r.hasSuffix("-warning") && !r.hasSuffix("-report")) }
        if r.hasSuffix("-error") { return ("Errore: " + k, true) }
        return nil
    }

    static func cancel(_ id: String) -> String {
        return run("/usr/bin/cancel", [id]).out
    }

    private static var hostCache: [String: String] = [:]
    private static let cacheLock = NSLock()

    /// Indirizzo della stampante ricavato dalla coda di stampa, anche se il Mac la vede via Bonjour (dnssd://).
    static func guessHost(_ printer: String) -> String {
        guard !printer.isEmpty else { return "" }
        cacheLock.lock(); let cached = hostCache[printer]; cacheLock.unlock()
        if let c = cached { return c }
        let out = run("/usr/bin/lpstat", ["-v", printer]).out
        var host = ""
        if !out.contains("dnssd://"),
           let r = out.range(of: "(ipps?|socket|lpd|https?)://([^/:\\s?]+)", options: .regularExpression) {
            let s = String(out[r])
            if let sep = s.range(of: "://") { host = String(s[sep.upperBound...]) }
        } else if let r = out.range(of: "dnssd://[^\\s]+", options: .regularExpression) {
            // dnssd://Nome%20Stampante._ipp._tcp.local./?uuid=...  ->  chiede a Bonjour il nome di rete
            let uri = String(out[r]).dropFirst("dnssd://".count)
            let enc = uri.components(separatedBy: "._").first ?? ""
            let name = enc.removingPercentEncoding ?? enc
            let type = uri.contains("._ipps._tcp") ? "_ipps._tcp" : "_ipp._tcp"
            if !name.isEmpty {
                let res = run("/usr/bin/dns-sd", ["-L", name, type, "local"], timeout: 2.5).out
                if let m = res.range(of: "reached at [^ :]+", options: .regularExpression) {
                    host = String(res[m].dropFirst("reached at ".count))
                    if host.hasSuffix(".") { host.removeLast() }
                }
            }
        }
        if !host.isEmpty { cacheLock.lock(); hostCache[printer] = host; cacheLock.unlock() }
        return host
    }

    /// Opzioni del driver (lpoptions -l): chiave, nome, valori e valore predefinito.
    static var duplexCache: [String: [String: Any]?] = [:]
    static func duplexOption(_ printer: String) -> [String: Any]? {
        if let c = duplexCache[printer] { return c }
        let o = driverOptions(printer).first { dstr($0["key"]).range(of: "duplex", options: .caseInsensitive) != nil }
        duplexCache[printer] = o
        return o
    }

    static var cutCache: [String: [String: Any]?] = [:]
    static func cutOption(_ printer: String) -> [String: Any]? {
        if let c = cutCache[printer] { return c }
        let o = driverOptions(printer).first { dstr($0["key"]).range(of: "cut", options: .caseInsensitive) != nil }
        cutCache[printer] = o
        return o
    }

    static func driverOptions(_ printer: String) -> [[String: Any]] {
        guard !printer.isEmpty else { return [] }
        let skip: Set<String> = ["PageSize", "PageRegion", "ImageableArea", "PaperDimension", "media", "orientation-requested"]
        var out: [[String: Any]] = []
        for line in run("/usr/bin/lpoptions", ["-p", printer, "-l"]).out.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let head = line[..<colon]
            let parts = head.split(separator: "/", maxSplits: 1).map(String.init)
            guard let key = parts.first, !key.isEmpty, !skip.contains(key) else { continue }
            var def = ""
            var vals: [String] = []
            for v in line[line.index(after: colon)...].split(separator: " ") {
                var s = String(v)
                if s.hasPrefix("*") { s.removeFirst(); def = s }
                if !s.isEmpty { vals.append(s) }
            }
            guard vals.count > 1 else { continue }
            out.append(["key": key, "label": parts.count > 1 ? parts[1] : key, "values": vals, "def": def])
        }
        return out
    }

    static func lpArgs(_ st: [String: Any], pdf: URL, across: Double, length: Double, copies: Int, paper: String = "") -> [String] {
        let media: String
        switch paper {
        case "A4", "A3": media = paper
        default: media = "Custom.\(Int(across.rounded()))x\(Int(length.rounded()))mm"
        }
        var a = ["-d", dstr(st["printer"]), "-n", String(max(1, copies)),
                 "-o", "media=" + media,
                 "-o", "fit-to-page=false", "-o", "print-scaling=none",
                 "-o", "orientation-requested=3", "-o", "nopdfAutoRotate",
                 "-o", "print-color-mode=" + (dstr(st["color"]) == "monochrome" ? "monochrome" : "color"),
                 "-t", pdf.deletingPathExtension().lastPathComponent]
        let q = dstr(st["quality"])
        if !q.isEmpty { a += ["-o", "print-quality=" + q] }
        // taglio del rotolo: sempre attivo salvo «stampa continua»
        var drv = (st["driver"] as? [String: Any]) ?? [:]
        if paper.isEmpty && dstr(st["ptype"]) != "fogli" {
            let wantCut = st["cut"] == nil ? true : dbool(st["cut"])
            if let o = cutOption(dstr(st["printer"])), let key = o["key"] as? String, let vals = o["values"] as? [String] {
                let on = vals.first { $0.range(of: "page|on|true|yes|auto|cut", options: [.regularExpression, .caseInsensitive]) != nil
                                      && $0.range(of: "none|off|no|disable|false|job", options: [.regularExpression, .caseInsensitive]) == nil }
                let off = vals.first { $0.range(of: "none|off|^no|disable|false", options: [.regularExpression, .caseInsensitive]) != nil }
                if let v = wantCut ? on : off { drv[key] = v }
            } else if wantCut {
                a += ["-o", "finishings=60"]      // IPP: taglio dopo ogni pagina
            }
        }
        // opzioni del driver scelte per questa stampante (tipo di carta, alimentazione…)
        for (k, v) in drv.sorted(by: { $0.key < $1.key }) {
            let s = dstr(v)
            if !s.isEmpty && k.range(of: "^[A-Za-z0-9_.\\-]+$", options: .regularExpression) != nil { a += ["-o", "\(k)=\(s)"] }
        }
        let intent = dstr(st["intent"])
        if !intent.isEmpty { a += ["-o", "print-rendering-intent=" + intent] }
        // fronte/retro sempre esplicito: alcune code (Brother, AirPrint) hanno il fronte-retro come predefinito
        if !paper.isEmpty {
            let sides = dstr(st["sides"]).isEmpty ? "one-sided" : dstr(st["sides"])
            a += ["-o", "sides=" + sides]
            if let o = duplexOption(dstr(st["printer"])), let key = o["key"] as? String, let vals = o["values"] as? [String] {
                let want: String?
                switch sides {
                case "two-sided-long-edge": want = vals.first { $0.range(of: "NoTumble|LongEdge|DuplexNoTumble", options: [.regularExpression, .caseInsensitive]) != nil }
                case "two-sided-short-edge": want = vals.first { $0.range(of: "Tumble|ShortEdge", options: [.regularExpression, .caseInsensitive]) != nil && $0.range(of: "NoTumble", options: .caseInsensitive) == nil }
                default: want = vals.first { $0.range(of: "^(None|Off|False|Simplex|OneSided)$", options: [.regularExpression, .caseInsensitive]) != nil }
                }
                if let w = want { a += ["-o", "\(key)=\(w)"] }   // dopo le opzioni del driver: vince questa
            }
        }
        if copies > 1 && !paper.isEmpty { a += ["-o", "collate=true"] }
        for opt in dstr(st["extra"]).split(separator: " ") where !opt.isEmpty { a += ["-o", String(opt)] }
        return a + [pdf.path]
    }

    static func shellLine(_ args: [String]) -> String {
        return "lp " + args.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
    }
}

// MARK: - IPP (Get-Printer-Attributes)

enum IPP {
    static let attrs = ["printer-make-and-model", "printer-state", "printer-state-reasons", "printer-state-message",
                        "marker-names", "marker-levels", "marker-colors", "media-ready",
                        "printer-alert-description", "printer-firmware-string-version"]

    private static func attr(_ tag: UInt8, _ name: String, _ value: Data) -> Data {
        var d = Data([tag])
        let n = Array(name.utf8)
        d.append(UInt8(n.count >> 8)); d.append(UInt8(n.count & 0xff)); d.append(contentsOf: n)
        d.append(UInt8(value.count >> 8)); d.append(UInt8(value.count & 0xff)); d.append(value)
        return d
    }

    static func request(uri: String) -> Data {
        var d = Data([2, 0, 0x00, 0x0B, 0, 0, 0, 1, 0x01])
        d.append(attr(0x47, "attributes-charset", Data("utf-8".utf8)))
        d.append(attr(0x48, "attributes-natural-language", Data("it".utf8)))
        d.append(attr(0x45, "printer-uri", Data(uri.utf8)))
        for (i, a) in attrs.enumerated() { d.append(attr(0x44, i == 0 ? "requested-attributes" : "", Data(a.utf8))) }
        d.append(0x03)
        return d
    }

    static func parse(_ data: Data) -> (status: Int, attrs: [String: [Any]]) {
        let b = [UInt8](data)
        guard b.count >= 8 else { return (0xffff, [:]) }
        let status = Int(b[2]) << 8 | Int(b[3])
        var i = 8, out: [String: [Any]] = [:], last: String?, depth = 0
        func u16(_ k: Int) -> Int { return k + 1 < b.count ? Int(b[k]) << 8 | Int(b[k + 1]) : 0 }
        while i < b.count {
            let tag = b[i]; i += 1
            if tag == 0x03 { break }
            if tag < 0x10 { continue }
            let nl = u16(i); i += 2
            guard i + nl <= b.count else { break }
            let name = String(bytes: b[i..<(i + nl)], encoding: .utf8) ?? ""; i += nl
            let vl = u16(i); i += 2
            guard i + vl <= b.count else { break }
            let raw = Array(b[i..<(i + vl)]); i += vl
            if tag == 0x34 { depth += 1; if depth == 1 && !name.isEmpty { last = nil }; continue }
            if tag == 0x37 { depth = max(0, depth - 1); continue }
            if depth > 0 { continue }
            var val: Any
            if (tag == 0x21 || tag == 0x23) && raw.count == 4 {
                val = Int(Int32(bitPattern: UInt32(raw[0]) << 24 | UInt32(raw[1]) << 16 | UInt32(raw[2]) << 8 | UInt32(raw[3])))
            } else if tag == 0x22 {
                val = (raw.first ?? 0) != 0
            } else {
                val = String(bytes: raw, encoding: .utf8) ?? ""
            }
            if !name.isEmpty {
                last = name
                out[name, default: []].append(val)
            } else if let l = last {
                out[l, default: []].append(val)
            }
        }
        return (status, out)
    }

    static func status(host: String, timeout: TimeInterval = 4, quick: Bool = false) throws -> [String: Any] {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { throw LayoutError(message: "indirizzo della stampante non impostato") }
        var lastErr = "nessuna risposta"
        for path in quick ? ["/ipp/print"] : ["/ipp/print", "/ipp/printer", "/ipp"] {
            guard let url = URL(string: "http://\(h):631\(path)") else { continue }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            req.httpMethod = "POST"
            req.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
            req.httpBody = request(uri: "ipp://\(h)\(path)")
            let sem = DispatchSemaphore(value: 0)
            var result: Data?
            var err: Error?
            URLSession.shared.dataTask(with: req) { d, _, e in result = d; err = e; sem.signal() }.resume()
            _ = sem.wait(timeout: .now() + timeout + 1)
            if let d = result {
                let (st, a) = parse(d)
                if st < 0x0100 && !a.isEmpty { return summarize(a) }
                lastErr = String(format: "IPP status 0x%04x", st)
            } else if let e = err {
                lastErr = e.localizedDescription
            }
        }
        throw LayoutError(message: lastErr)
    }

    static func summarize(_ a: [String: [Any]]) -> [String: Any] {
        let names = a["marker-names"] ?? [], levels = a["marker-levels"] ?? [], colors = a["marker-colors"] ?? []
        var markers: [[String: Any]] = []
        for (k, n) in names.enumerated() {
            let lv = k < levels.count ? (levels[k] as? Int ?? -1) : -1
            var c = k < colors.count ? dstr(colors[k], "#888888") : "#888888"
            if c.hasPrefix("#") { c.removeFirst() }
            markers.append(["name": dstr(n), "level": lv, "color": "#" + c])
        }
        let states = [3: "pronta", 4: "in stampa", 5: "ferma"]
        let st = (a["printer-state"]?.first as? Int) ?? 0
        let reasons = (a["printer-state-reasons"] ?? []).map { dstr($0) }.filter { $0 != "none" }
        return ["model": dstr(a["printer-make-and-model"]?.first), "state": states[st] ?? "?",
                "reasons": reasons, "message": dstr(a["printer-state-message"]?.first),
                "media": (a["media-ready"] ?? []).map { dstr($0) },
                "alerts": (a["printer-alert-description"] ?? []).map { dstr($0) },
                "firmware": dstr(a["printer-firmware-string-version"]?.first), "markers": markers]
    }
}
