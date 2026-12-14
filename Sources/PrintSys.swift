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
        let deadline = Date().addingTimeInterval(timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate() }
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

    static func cancel(_ id: String) -> String {
        return run("/usr/bin/cancel", [id]).out
    }

    /// Indirizzo del plotter ricavato dalla coda di stampa (se possibile).
    static func guessHost(_ printer: String) -> String {
        guard !printer.isEmpty else { return "" }
        let out = run("/usr/bin/lpstat", ["-v", printer]).out
        if !out.contains("dnssd://"),
           let r = out.range(of: "(ipps?|socket|lpd|https?)://([^/:\\s?]+)", options: .regularExpression) {
            let s = String(out[r])
            if let sep = s.range(of: "://") { return String(s[sep.upperBound...]) }
        }
        return ""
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

    static func status(host: String, timeout: TimeInterval = 4) throws -> [String: Any] {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { throw LayoutError(message: "indirizzo del plotter non impostato") }
        var lastErr = "nessuna risposta"
        for path in ["/ipp/print", "/ipp/printer", "/ipp"] {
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
