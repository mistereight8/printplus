import Cocoa
import Quartz
import ImageIO

// MARK: - PDF «schiacciato»: ogni pagina diventa un'immagine, con filigrana e blocco facoltativi

enum Protect {
    static func flatten(_ src: URL, dpi: Double, watermark: String, lock: Bool) throws -> URL {
        guard let doc = PDFDocument(url: src) else { throw LayoutError(message: "PDF da proteggere non leggibile") }
        let out = src.deletingLastPathComponent().appendingPathComponent(src.deletingPathExtension().lastPathComponent + " (immagine).pdf")
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        var info: [String: Any] = [kCGPDFContextCreator as String: "Print+", kCGPDFContextTitle as String: src.deletingPathExtension().lastPathComponent]
        if lock {
            info[kCGPDFContextOwnerPassword as String] = UUID().uuidString
            info[kCGPDFContextAllowsCopying as String] = false
            info[kCGPDFContextAllowsPrinting as String] = true
        }
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, info as CFDictionary) else { throw LayoutError(message: "impossibile creare il PDF") }
        for i in 0..<doc.pageCount {
            guard let p = doc.page(at: i), let cg = p.pageRef else { continue }
            let b = p.bounds(for: .mediaBox)
            // risoluzione richiesta, ma al massimo ~ 14000 px sul lato lungo
            var k = CGFloat(dpi) / 72
            k = min(k, 14000 / max(b.width, b.height))
            let W = max(1, Int(b.width * k)), H = max(1, Int(b.height * k))
            guard let bm = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            bm.setFillColor(NSColor.white.cgColor); bm.fill(CGRect(x: 0, y: 0, width: W, height: H))
            bm.interpolationQuality = .high
            bm.scaleBy(x: k, y: k); bm.translateBy(x: -b.minX, y: -b.minY)
            Composer.drawPage(bm, p, cg)
            if !watermark.isEmpty { drawWatermark(bm, b, watermark) }
            guard let img = bm.makeImage() else { continue }
            // JPEG ad alta qualità: il PDF resta di dimensioni ragionevoli
            let data = NSMutableData()
            var page = img
            if let d = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                if CGImageDestinationFinalize(d), let s = CGImageSourceCreateWithData(data, nil), let j = CGImageSourceCreateImageAtIndex(s, 0, nil) { page = j }
            }
            var mb = CGRect(origin: .zero, size: b.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &mb, length: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.draw(page, in: mb)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out
    }

    static func drawWatermark(_ ctx: CGContext, _ b: CGRect, _ text: String) {
        ctx.saveGState()
        let size = max(14, min(b.width, b.height) / 22)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: size),
                                                    .foregroundColor: NSColor(calibratedWhite: 0.55, alpha: 0.16)]
        let s = NSAttributedString(string: text.uppercased(), attributes: attrs)
        let line = CTLineCreateWithAttributedString(s)
        let w = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.translateBy(x: b.midX, y: b.midY)
        ctx.rotate(by: .pi / 6)
        let stepY = size * 5, stepX = CGFloat(w) + size * 4
        let R = hypot(b.width, b.height)
        var y = -R
        var row = 0
        while y < R {
            var x = -R + (row % 2 == 0 ? 0 : stepX / 2)
            while x < R {
                ctx.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(line, ctx)
                x += stepX
            }
            y += stepY; row += 1
        }
        ctx.restoreGState()
    }
}

// MARK: - Togli prezzi: trova importi e colonne di prezzo nel testo del PDF

enum Prices {
    /// Rettangoli da coprire (mm della pagina come appare, origine in alto a sinistra), pagina per pagina.
    static func find(_ f: LoadedPDF, alsoPercent: Bool) -> [Int: [[Double]]] {
        var out: [Int: [[Double]]] = [:]
        guard let money = try? NSRegularExpression(pattern: "(€\\s?|EUR\\s?)?-?\\d{1,3}(?:[.\\s]\\d{3})*,\\d{2}(\\s?€|\\s?EUR)?|€\\s?-?\\d+(?:,\\d{1,2})?", options: []),
              let header = try? NSRegularExpression(pattern: "prezz|import|total|euro|€|costo|valore|subtotal|sconto|ribasso|oneri", options: [.caseInsensitive]),
              let pct = try? NSRegularExpression(pattern: "-?\\d{1,3}(?:,\\d{1,2})?\\s?%", options: []) else { return out }
        for i in 0..<f.doc.pageCount {
            guard let p = f.doc.page(at: i), let s = p.string, !s.isEmpty else { continue }
            let ns = s as NSString
            let dt = Composer.displayTransform(p)
            let db = p.bounds(for: .cropBox).applying(dt)
            func rect(_ r: NSRange) -> CGRect {
                var u = CGRect.null
                for k in r.location..<(r.location + r.length) {
                    let ch = ns.character(at: k)
                    if ch == 10 || ch == 13 || ch == 32 || ch == 9 { continue }
                    let b = p.characterBounds(at: k)
                    if b.width > 0 && b.height > 0 && b.width < 200 { u = u.union(b) }
                }
                return u
            }
            func mm(_ r: CGRect) -> [Double] {
                let q = r.applying(dt)
                let x = (q.minX - db.minX) / MM, y = (db.height - (q.maxY - db.minY)) / MM
                return [Double(x) - 0.6, Double(y) - 0.6, Double(q.width / MM) + 1.2, Double(q.height / MM) + 1.2]
            }
            // colonne di prezzo: posizione orizzontale delle intestazioni (in spazio pagina)
            var cols: [ClosedRange<CGFloat>] = []
            var heads: [CGRect] = []
            for m in header.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
                let r = rect(m.range)
                if !r.isNull { cols.append((r.minX - 12)...(r.maxX + 12)); heads.append(r) }
            }
            var rects: [[Double]] = []
            for m in money.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
                let t = ns.substring(with: m.range)
                let r = rect(m.range)
                if r.isNull { continue }
                let euro = t.contains("€") || t.contains("EUR")
                // stessa riga di una parola «totale/importo…»: è un prezzo
                let sameLine = heads.contains { abs($0.midY - r.midY) < max(4, r.height) }
                let inCol = cols.contains { $0.contains(r.midX) }
                if euro || inCol || sameLine { rects.append(mm(r)) }
            }
            if alsoPercent {
                for m in pct.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
                    let r = rect(m.range); if !r.isNull { rects.append(mm(r)) }
                }
            }
            if !rects.isEmpty { out[i + 1] = rects }
        }
        return out
    }
}

// MARK: - Livelli del PDF (OCG): elenco e nuova copia con livelli accesi/spenti

enum Layers {
    static func list(_ url: URL) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1) else { return [] }
        let objs = PDFRepair.parse(data, text)
        let off = offSet(objs)
        return objs.filter { $0.dict.range(of: "/Type\\s*/OCG\\b", options: .regularExpression) != nil }.map {
            ["id": $0.num, "name": name($0.dict), "on": !off.contains($0.num)]
        }
    }

    /// Nome del livello: stringa letterale (...) o esadecimale <FEFF...> (UTF-16).
    static func name(_ d: String) -> String {
        if let r = d.range(of: "/Name\\s*<([0-9A-Fa-f\\s]+)>", options: .regularExpression) {
            let hex = d[r].components(separatedBy: "<").last!.replacingOccurrences(of: ">", with: "").filter { !$0.isWhitespace }
            var bytes: [UInt8] = []
            var i = hex.startIndex
            while let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex), i < hex.endIndex { bytes.append(UInt8(hex[i..<j], radix: 16) ?? 32); i = j }
            if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
                return String(data: Data(bytes.dropFirst(2)), encoding: .utf16BigEndian) ?? "?"
            }
            return String(bytes: bytes, encoding: .isoLatin1) ?? "?"
        }
        if let r = d.range(of: "/Name\\s*\\(([^)]*)\\)", options: .regularExpression) {
            var s = String(d[r]); s = String(s[s.index(after: s.firstIndex(of: "(")!)...].dropLast())
            if s.hasPrefix("\u{FE}\u{FF}"), let dd = s.data(using: .isoLatin1) { return String(data: dd.dropFirst(2), encoding: .utf16BigEndian) ?? s }
            return s
        }
        return "Livello"
    }

    static func offSet(_ objs: [PDFRepair.Obj]) -> Set<Int> {
        // /OFF [ n 0 R ... ] dove compare (catalogo o oggetto OCProperties)
        var out = Set<Int>()
        for o in objs {
            guard let r = o.dict.range(of: "/OFF\\s*\\[[^\\]]*\\]", options: .regularExpression) else { continue }
            let part = String(o.dict[r])
            if let re = try? NSRegularExpression(pattern: "(\\d+)\\s+\\d+\\s+R", options: []) {
                let pn = part as NSString
                for m in re.matches(in: part, options: [], range: NSRange(location: 0, length: pn.length)) {
                    if let n = Int(pn.substring(with: m.range(at: 1))) { out.insert(n) }
                }
            }
        }
        return out
    }

    /// Copia del PDF con i livelli indicati spenti (aggiornamento incrementale del catalogo).
    static func apply(_ url: URL, off: Set<Int>) -> URL? {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1) else { return nil }
        let objs = PDFRepair.parse(data, text)
        let ocgs = objs.filter { $0.dict.range(of: "/Type\\s*/OCG\\b", options: .regularExpression) != nil }
        guard !ocgs.isEmpty, let cat = objs.first(where: { $0.dict.range(of: "/Type\\s*/Catalog\\b", options: .regularExpression) != nil }) else { return nil }
        var d = cat.dict.trimmingCharacters(in: .whitespacesAndNewlines)
        // togli /OCProperties (riferimento o dizionario annidato)
        if let r = d.range(of: "/OCProperties") {
            var i = r.upperBound
            while i < d.endIndex, d[i].isWhitespace { i = d.index(after: i) }
            var end = i
            if d[i...].hasPrefix("<<") {
                var depth = 0
                var j = i
                while j < d.endIndex {
                    if d[j...].hasPrefix("<<") { depth += 1; j = d.index(j, offsetBy: 2); continue }
                    if d[j...].hasPrefix(">>") { depth -= 1; j = d.index(j, offsetBy: 2); if depth == 0 { break }; continue }
                    j = d.index(after: j)
                }
                end = j
            } else if let m = d[i...].range(of: "^\\d+\\s+\\d+\\s+R", options: .regularExpression) {
                end = m.upperBound
            }
            d.removeSubrange(r.lowerBound..<end)
        }
        let refs = ocgs.map { "\($0.num) \($0.gen) R" }.joined(separator: " ")
        let offRefs = ocgs.filter { off.contains($0.num) }.map { "\($0.num) \($0.gen) R" }.joined(separator: " ")
        let ocp = "/OCProperties << /OCGs [\(refs)] /D << /BaseState /ON /OFF [\(offRefs)] /Order [\(refs)] >> >>"
        guard let close = d.range(of: ">>", options: .backwards) else { return nil }
        d.replaceSubrange(close, with: ocp + " >>")
        // il catalogo non è uno stream: lo si riscrive come oggetto semplice
        return PDFRepair.appendObjects(data, text, [(cat.num, cat.gen, d)], name: url.lastPathComponent)
    }
}
