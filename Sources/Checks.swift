import Cocoa
import Quartz

/// Controllo preventivo dei PDF: protezione, font non incorporati, immagini a bassa risoluzione, pagine vuote.
enum Checks {
    static let standard14: Set<String> = ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
                                          "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
                                          "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique",
                                          "Symbol", "ZapfDingbats", "Arial", "ArialMT", "Arial-BoldMT", "TimesNewRomanPSMT"]

    private static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var p: UnsafePointer<Int8>?
        guard CGPDFDictionaryGetName(d, key, &p), let q = p else { return nil }
        return String(cString: q)
    }

    private static func dict(_ d: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var r: CGPDFDictionaryRef?
        return CGPDFDictionaryGetDictionary(d, key, &r) ? r : nil
    }

    private static func embedded(_ fd: CGPDFDictionaryRef) -> Bool {
        var s: CGPDFStreamRef?
        return CGPDFDictionaryGetStream(fd, "FontFile", &s) || CGPDFDictionaryGetStream(fd, "FontFile2", &s)
            || CGPDFDictionaryGetStream(fd, "FontFile3", &s)
    }

    /// Font non incorporati di un dizionario di font (anche Type0 con DescendantFonts).
    private static func fontProblem(_ font: CGPDFDictionaryRef) -> String? {
        let sub = name(font, "Subtype") ?? ""
        if sub == "Type3" { return nil }
        var target = font
        if sub == "Type0" {
            var arr: CGPDFArrayRef?
            var df: CGPDFDictionaryRef?
            if CGPDFDictionaryGetArray(font, "DescendantFonts", &arr), let a = arr, CGPDFArrayGetDictionary(a, 0, &df), let d = df {
                target = d
            }
        }
        var base = name(font, "BaseFont") ?? "?"
        if let plus = base.firstIndex(of: "+"), base.distance(from: base.startIndex, to: plus) == 6 { return nil }  // sottoinsieme incorporato
        guard let fd = dict(target, "FontDescriptor") else {
            base = base.replacingOccurrences(of: ",", with: "-")
            return standard14.contains(base) ? nil : base
        }
        if embedded(fd) { return nil }
        return standard14.contains(base) ? nil : base
    }

    static func check(_ f: LoadedPDF) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let doc = f.doc
        if doc.isEncrypted {
            out.append(["page": 0, "level": doc.allowsPrinting ? "warn" : "err",
                        "text": doc.allowsPrinting ? "PDF protetto: la stampa è permessa, ma alcune funzioni potrebbero non andare"
                                                   : "Il PDF non permette la stampa (protetto dall'autore)"])
        }
        if let cat = doc.documentRef?.catalog, let oc = dict(cat, "OCProperties") {
            var off: CGPDFArrayRef?
            if let d = dict(oc, "D"), CGPDFDictionaryGetArray(d, "OFF", &off), let a = off, CGPDFArrayGetCount(a) > 0 {
                out.append(["page": 0, "level": "warn",
                            "text": "Il PDF ha \(CGPDFArrayGetCount(a)) livelli nascosti (es. sfondi di AutoCAD): Print+ li lascia nascosti come Anteprima"])
            }
        }
        var fonts = Set<String>()
        let n = min(doc.pageCount, 80)
        for i in 0..<n {
            guard let page = doc.page(at: i), let cg = page.pageRef, let pd = cg.dictionary,
                  let res = dict(pd, "Resources") else { continue }
            if let fd = dict(res, "Font") {
                CGPDFDictionaryApplyBlock(fd, { _, obj, _ in
                    var d: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(obj, .dictionary, &d), let dd = d, let p = Checks.fontProblem(dd) { fonts.insert(p) }
                    return true
                }, nil)
            }
            // immagini grandi a bassa risoluzione (stima: se occupassero tutta la tavola)
            if let xo = dict(res, "XObject") {
                let b = page.bounds(for: .cropBox)
                let inches = max(b.width, b.height) / 72
                var worst = Int.max
                CGPDFDictionaryApplyBlock(xo, { _, obj, _ in
                    var st: CGPDFStreamRef?
                    guard CGPDFObjectGetValue(obj, .stream, &st), let s = st, let sd = CGPDFStreamGetDictionary(s),
                          Checks.name(sd, "Subtype") == "Image" else { return true }
                    var w: CGPDFInteger = 0, h: CGPDFInteger = 0
                    guard CGPDFDictionaryGetInteger(sd, "Width", &w), CGPDFDictionaryGetInteger(sd, "Height", &h) else { return true }
                    if w * h > 1_500_000 {   // solo immagini grandi (sfondi, render, scansioni)
                        let dpi = Int(Double(max(w, h)) / Double(inches))
                        worst = min(worst, dpi)
                    }
                    return true
                }, nil)
                if worst < 100 {
                    out.append(["page": i + 1, "level": "warn",
                                "text": "Immagine a bassa risoluzione: circa \(worst) dpi se occupa tutta la tavola (consigliati almeno 150)"])
                }
            }
            if i < 80 && hasTransparency(res) {
                out.append(["page": i + 1, "level": "warn", "kind": "transp",
                            "text": "Contiene trasparenze o fusioni: se la stampa esce con fondi neri o colori sbagliati usa «Stampa come immagine»"])
            }
            if i < 30 && isBlank(page) {
                out.append(["page": i + 1, "level": "warn", "text": "Pagina vuota"])
            }
        }
        if !fonts.isEmpty {
            let list = fonts.sorted().prefix(6).joined(separator: ", ")
            out.append(["page": 0, "level": "warn",
                        "text": "Font non incorporati (\(list)\(fonts.count > 6 ? "…" : "")): i testi potrebbero cambiare aspetto"])
        }
        for (i, p) in f.pages.enumerated() where p.fmt == "non UNI" && i < 80 {
            if max(p.w, p.h) > 1300 || min(p.w, p.h) > 914 {
                out.append(["page": i + 1, "level": "warn", "text": String(format: "Formato molto grande (%.0f × %.0f mm)", p.w, p.h)])
            }
        }
        return out
    }

    /// Trasparenze: ExtGState con SMask, CA/ca < 1 o fusione non Normal; gruppi di trasparenza; immagini con SMask.
    static func hasTransparency(_ res: CGPDFDictionaryRef, depth: Int = 0) -> Bool {
        if depth > 3 { return false }
        var found = false
        if let gs = dict(res, "ExtGState") {
            CGPDFDictionaryApplyBlock(gs, { _, obj, _ in
                var d: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(obj, .dictionary, &d), let g = d else { return true }
                var o: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(g, "SMask", &o), let oo = o, CGPDFObjectGetType(oo) == .dictionary { found = true }
                if let bm = Checks.name(g, "BM"), bm != "Normal", bm != "Compatible" { found = true }
                var a: CGPDFReal = 1
                if CGPDFDictionaryGetNumber(g, "ca", &a), a < 0.999 { found = true }
                if CGPDFDictionaryGetNumber(g, "CA", &a), a < 0.999 { found = true }
                return !found
            }, nil)
        }
        if found { return true }
        if let xo = dict(res, "XObject") {
            CGPDFDictionaryApplyBlock(xo, { _, obj, _ in
                var st: CGPDFStreamRef?
                guard CGPDFObjectGetValue(obj, .stream, &st), let s = st, let sd = CGPDFStreamGetDictionary(s) else { return true }
                var sm: CGPDFStreamRef?
                if CGPDFDictionaryGetStream(sd, "SMask", &sm) { found = true; return false }
                if let g = Checks.dict(sd, "Group"), Checks.name(g, "S") == "Transparency" { found = true; return false }
                if let r2 = Checks.dict(sd, "Resources"), Checks.hasTransparency(r2, depth: depth + 1) { found = true; return false }
                return true
            }, nil)
        }
        return found
    }

    static func isBlank(_ page: PDFPage) -> Bool {
        let b = page.bounds(for: .cropBox)
        let k: CGFloat = 120 / max(b.width, b.height)
        let img = page.thumbnail(of: NSSize(width: max(1, b.width * k), height: max(1, b.height * k)), for: .cropBox)
        var rect = NSRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var i = 0
        while i < buf.count {
            if buf[i] < 245 || buf[i + 1] < 245 || buf[i + 2] < 245 { return false }
            i += 4
        }
        return true
    }
}
