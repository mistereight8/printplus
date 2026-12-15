import Cocoa
import Quartz
import CoreImage
import Vision
import ImageIO

// MARK: - Stampa di prova intelligente: un A4 con i punti critici della tavola in scala 1:1 rispetto alla stampa

enum SmartProof {
    struct Win { var x: Int; var y: Int; var kind: String; var score: Double }

    /// r: tavola come verrà stampata (scala r.s, eventuale porzione). Restituisce le zone scelte (mm pagina).
    static func build(_ r: Ref, to url: URL) throws -> [[String: Any]] {
        guard let page = r.file.doc.page(at: r.page) else { throw LayoutError(message: "pagina non trovata") }
        let pw = r.pw > 0 ? r.pw : r.w, ph = r.ph > 0 ? r.ph : r.h
        let s = max(0.01, r.s)
        // finestra di prova sul foglio A4 (mm di stampa) e la stessa in mm della pagina
        let TW = 94.0, TH = 80.0
        let tw = TW / s, th = TH / s
        let area = r.crop ?? CGRect(x: 0, y: 0, width: pw, height: ph)
        // analisi su un'immagine piccola della pagina (orientata come appare)
        let a = min(2.0, 2200 / max(pw, ph))                  // pixel per mm di pagina
        let W = max(1, Int(pw * a)), H = max(1, Int(ph * a))
        let thumb = page.thumbnail(of: NSSize(width: W, height: H), for: .cropBox)
        var rr = NSRect(x: 0, y: 0, width: W, height: H)
        guard let cgi = thumb.cgImage(forProposedRect: &rr, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let raw = ctx.data else { throw LayoutError(message: "analisi della tavola non riuscita") }
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.draw(cgi, in: CGRect(x: 0, y: 0, width: W, height: H))
        let px = raw.bindMemory(to: UInt8.self, capacity: W * H * 4)
        // mappe: inchiostro, bordi, colore (riga 0 = in alto: il contesto ha origine in basso)
        var lum = [UInt8](repeating: 255, count: W * H), sat = [UInt8](repeating: 0, count: W * H)
        for y in 0..<H {
            for x in 0..<W {
                let i = (y * W + x) * 4   // la prima riga in memoria è quella in alto
                let R = Int(px[i]), G = Int(px[i + 1]), B = Int(px[i + 2])
                lum[y * W + x] = UInt8((R * 299 + G * 587 + B * 114) / 1000)
                sat[y * W + x] = UInt8(max(R, G, B) - min(R, G, B))
            }
        }
        let ww = max(4, Int(tw * a)), wh = max(4, Int(th * a))
        let x0 = max(0, Int(area.minX * a)), y0 = max(0, Int(area.minY * a))
        let x1 = min(W, Int(area.maxX * a)), y1 = min(H, Int(area.maxY * a))
        var wins: [(Int, Int, Double, Double, Double, Double)] = []   // x, y, ink, edges, colour, dark
        let stepX = max(2, ww / 3), stepY = max(2, wh / 3)
        var y = y0
        while y + min(wh, y1 - y0) <= y1 {
            var x = x0
            while x + min(ww, x1 - x0) <= x1 {
                var ink = 0, edge = 0, col = 0, dark = 0, n = 0
                let ex = min(x + ww, x1), ey = min(y + wh, y1)
                var yy = y
                while yy < ey - 1 {
                    var xx = x
                    while xx < ex - 1 {
                        let v = Int(lum[yy * W + xx])
                        if v < 200 { ink += 1 }
                        if v < 60 { dark += 1 }
                        if abs(v - Int(lum[yy * W + xx + 1])) + abs(v - Int(lum[(yy + 1) * W + xx])) > 60 { edge += 1 }
                        if sat[yy * W + xx] > 40 { col += 1 }
                        n += 1; xx += 1
                    }
                    yy += 1
                }
                if n > 0 { wins.append((x, y, Double(ink) / Double(n), Double(edge) / Double(n), Double(col) / Double(n), Double(dark) / Double(n))) }
                if x + ww >= x1 { break }
                x += stepX
            }
            if y + wh >= y1 { break }
            y += stepY
        }
        guard !wins.isEmpty else { throw LayoutError(message: "tavola vuota") }
        var chosen: [Win] = []
        func free(_ x: Int, _ y: Int) -> Bool { chosen.allSatisfy { abs($0.x - x) >= ww || abs($0.y - y) >= wh } }
        func pick(_ kind: String, _ score: ((Int, Int, Double, Double, Double, Double)) -> Double, min: Double) {
            guard chosen.count < 6 else { return }
            let c = wins.filter { $0.2 > 0.01 && free($0.0, $0.1) }.max { score($0) < score($1) }
            if let c = c, score(c) > min { chosen.append(Win(x: c.0, y: c.1, kind: kind, score: score(c))) }
        }
        pick("Render e colori", { $0.4 }, min: 0.15)
        pick("Testi e linee sottili", { $0.3 * (1 - $0.5) }, min: 0.02)
        pick("Retini e campiture", { $0.3 * $0.2 * (1 - abs($0.2 - 0.5)) }, min: 0.005)
        pick("Zone scure e pieni", { $0.5 }, min: 0.25)
        pick("Testi e linee sottili", { $0.3 * (1 - $0.5) }, min: 0.02)
        while chosen.count < 6 {
            let n = chosen.count
            pick("Dettaglio fitto", { $0.3 }, min: 0.01)
            if chosen.count == n { break }
        }
        // A4 verticale: 2 colonne × 3 righe
        let out = try Extra.newPDF(url)
        Extra.begin(out, 210, 297)
        let M: CGFloat = 8 * MM
        Extra.text(out, "PROVA A4 IN SCALA DI STAMPA — \(r.file.name) p.\(r.page + 1)", x: M, y: 297 * MM - 12 * MM, size: 11, bold: true)
        Extra.text(out, String(format: "Ogni riquadro è stampato esattamente come sulla tavola (%@). Controlla testi, linee sottili, retini e render prima di stampare il formato intero.",
                               Composer.scaleText(r).lowercased()), x: M, y: 297 * MM - 17 * MM, size: 7)
        var zones: [[String: Any]] = []
        for (i, c) in chosen.enumerated() {
            let col = i % 2, row = i / 2
            let rx = M + CGFloat(col) * (CGFloat(TW) * MM + 6 * MM)
            let ry = 297 * MM - 24 * MM - CGFloat(row + 1) * (CGFloat(TH) * MM + 9 * MM)
            let rect = CGRect(x: rx, y: ry, width: CGFloat(TW) * MM, height: CGFloat(TH) * MM)
            let mmX = Double(c.x) / a, mmY = Double(c.y) / a
            let crop = CGRect(x: mmX, y: mmY, width: min(tw, area.maxX - mmX), height: min(th, area.maxY - mmY))
            let dr = CGRect(x: rect.minX, y: rect.maxY - CGFloat(crop.height * s) * MM, width: CGFloat(crop.width * s) * MM, height: CGFloat(crop.height * s) * MM)
            out.saveGState()
            out.setFillColor(NSColor.white.cgColor); out.fill(dr)
            Extra.drawFitted(out, page, in: dr, autoRotate: false, crop: crop)
            out.restoreGState()
            out.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.4).cgColor); out.setLineWidth(0.4); out.stroke(rect)
            Extra.text(out, "\(i + 1). \(c.kind) — x \(Int(mmX))…\(Int(mmX + crop.width)), y \(Int(mmY))…\(Int(mmY + crop.height)) mm della tavola",
                       x: rect.minX, y: rect.minY - 4 * MM, size: 6.5)
            zones.append(["n": i + 1, "kind": c.kind, "x": mmX, "y": mmY, "w": crop.width, "h": crop.height])
        }
        out.endPDFPage(); out.closePDF()
        return zones
    }
}

// MARK: - Magic Layout: composizioni automatiche su griglia, senza AI

enum Magic {
    struct El { let page: PDFPage; let crop: CGRect?; let aspect: Double; let colour: Bool; let name: String }

    /// Righe giustificate: tutte le immagini con la stessa altezza per riga, larghezza piena. Restituisce i rettangoli (mm, origine in alto).
    static func justified(_ els: [Int], _ asp: [Double], in r: CGRect, gap: Double) -> [Int: CGRect] {
        guard !els.isEmpty, r.width > 10, r.height > 10 else { return [:] }
        func rows(_ h: Double) -> [[Int]] {
            var out: [[Int]] = [], cur: [Int] = [], w = 0.0
            for e in els {
                cur.append(e); w += asp[e] * h
                if w + gap * Double(cur.count - 1) >= Double(r.width) { out.append(cur); cur = []; w = 0 }
            }
            if !cur.isEmpty { out.append(cur) }
            return out
        }
        func layout(_ h: Double) -> ([Int: CGRect], Double) {
            var res: [Int: CGRect] = [:], y = Double(r.minY)
            let rs = rows(h)
            for (i, row) in rs.enumerated() {
                let sumA = row.map { asp[$0] }.reduce(0, +)
                let avail = Double(r.width) - gap * Double(row.count - 1)
                var rh = avail / sumA
                if i == rs.count - 1 && rh > h { rh = h }              // ultima riga: non ingrandire
                var x = Double(r.minX)
                for e in row { let w = asp[e] * rh; res[e] = CGRect(x: x, y: y, width: w, height: rh); x += w + gap }
                y += rh + gap
            }
            return (res, y - gap - Double(r.minY))
        }
        var lo = 5.0, hi = Double(r.height)
        for _ in 0..<40 { let mid = (lo + hi) / 2; if layout(mid).1 <= Double(r.height) { lo = mid } else { hi = mid } }
        let (res0, used) = layout(lo)
        var res = res0
        let dy = (Double(r.height) - used) / 2
        for k in res.keys { res[k] = res[k]!.offsetBy(dx: 0, dy: CGFloat(dy)) }
        return res
    }

    /// Rettangolo per contenere un elemento di proporzione a dentro r (centrato).
    static func fit(_ a: Double, in r: CGRect) -> CGRect {
        let w = min(Double(r.width), Double(r.height) * a), h = w / a
        return CGRect(x: Double(r.midX) - w / 2, y: Double(r.minY), width: w, height: h)
    }

    static func build(_ els: [El], format: String, landscape: Bool, title: String, project: String, logo: String, to url: URL) throws -> Int {
        guard !els.isEmpty else { throw LayoutError(message: "seleziona le tavole e le immagini da comporre") }
        let fm = Formats.size(format) ?? (841, 594)
        let PW = landscape ? max(fm.0, fm.1) : min(fm.0, fm.1), PH = landscape ? min(fm.0, fm.1) : max(fm.0, fm.1)
        let m = max(10, PW / 60), gap = max(4, PW / 150), head = max(18, PH / 18), foot = max(10, PH / 40)
        let content = CGRect(x: m, y: m + head, width: PW - 2 * m, height: PH - 2 * m - head - foot)
        let asp = els.map { $0.aspect }
        let all = Array(els.indices)
        let renders = all.filter { els[$0].colour }, drawings = all.filter { !els[$0].colour }
        let areas = els.map { e -> Double in let p = e.crop ?? e.page.bounds(for: .cropBox); return Double(p.width * p.height) }
        func area(_ i: Int) -> Double { return areas[i] }
        let hero = (renders.isEmpty ? all : renders).max { areas[$0] < areas[$1] } ?? 0
        let others = all.filter { $0 != hero }
        var variants: [(String, [Int: CGRect])] = []
        // 1. eroe a sinistra (62%), il resto a righe giustificate a destra
        do {
            let L = CGRect(x: content.minX, y: content.minY, width: content.width * 0.62 - CGFloat(gap) / 2, height: content.height)
            let R = CGRect(x: L.maxX + CGFloat(gap), y: content.minY, width: content.maxX - L.maxX - CGFloat(gap), height: content.height)
            var v = justified(others, asp, in: R, gap: gap)
            v[hero] = fit(asp[hero], in: L).offsetBy(dx: 0, dy: (L.height - fit(asp[hero], in: L).height) / 2)
            variants.append(("Eroe e colonna", v))
        }
        // 2. eroe in alto a tutta larghezza, il resto sotto
        do {
            let top = CGRect(x: content.minX, y: content.minY, width: content.width, height: content.height * 0.58)
            let bottom = CGRect(x: content.minX, y: top.maxY + CGFloat(gap), width: content.width, height: content.height - top.height - CGFloat(gap))
            var v = justified(others, asp, in: bottom, gap: gap)
            v[hero] = fit(asp[hero], in: top)
            variants.append(("Fascia", v))
        }
        // 3. tutto a righe giustificate (editoriale)
        variants.append(("Righe giustificate", justified(all, asp, in: content, gap: gap)))
        // 4. disegni a sinistra, render a destra (o metà e metà)
        if !drawings.isEmpty && !renders.isEmpty {
            let share = CGFloat(Double(drawings.map(area).reduce(0, +)) / Double(all.map(area).reduce(0, +))).clamped(0.35, 0.65)
            let L = CGRect(x: content.minX, y: content.minY, width: content.width * share - CGFloat(gap) / 2, height: content.height)
            let R = CGRect(x: L.maxX + CGFloat(gap), y: content.minY, width: content.maxX - L.maxX - CGFloat(gap), height: content.height)
            var v = justified(drawings, asp, in: L, gap: gap)
            for (k, r) in justified(renders, asp, in: R, gap: gap) { v[k] = r }
            variants.append(("Disegni e render", v))
        } else {
            // griglia modulare 3×N
            let cols = all.count <= 4 ? 2 : 3
            let rows = Int(ceil(Double(all.count) / Double(cols)))
            let cw = (Double(content.width) - gap * Double(cols - 1)) / Double(cols), ch = (Double(content.height) - gap * Double(rows - 1)) / Double(rows)
            var v: [Int: CGRect] = [:]
            for (i, e) in all.enumerated() {
                let cell = CGRect(x: Double(content.minX) + Double(i % cols) * (cw + gap), y: Double(content.minY) + Double(i / cols) * (ch + gap), width: cw, height: ch)
                v[e] = fit(asp[e], in: cell)
            }
            variants.append(("Griglia modulare", v))
        }
        let ctx = try Extra.newPDF(url)
        let df = DateFormatter(); df.dateFormat = "dd/MM/yyyy"
        for (name, v) in variants {
            Extra.begin(ctx, PW, PH)
            let Hp = CGFloat(PH) * MM
            Extra.text(ctx, title.isEmpty ? "Tavola di presentazione" : title, x: CGFloat(m) * MM, y: Hp - CGFloat(m + head * 0.55) * MM,
                       size: CGFloat(head) * 0.5 * MM, bold: true)
            if !project.isEmpty { Extra.text(ctx, project, x: CGFloat(m) * MM, y: Hp - CGFloat(m + head * 0.88) * MM, size: CGFloat(head) * 0.22 * MM) }
            Extra.text(ctx, "Magic Layout · \(name) · \(df.string(from: Date()))", x: CGFloat(m) * MM, y: CGFloat(m) * MM * 0.6,
                       size: CGFloat(foot) * 0.32 * MM, color: .gray)
            if let l = ImageSheet.logoImage(logo) {
                let h = CGFloat(foot) * 0.75 * MM, w = h * CGFloat(l.width) / CGFloat(l.height)
                ctx.draw(l, in: CGRect(x: CGFloat(PW - m) * MM - w, y: CGFloat(m) * MM * 0.4, width: w, height: h))
            }
            for (i, r) in v {
                let e = els[i]
                let pr = CGRect(x: r.minX * MM, y: Hp - r.maxY * MM, width: r.width * MM, height: r.height * MM)
                Extra.drawFitted(ctx, e.page, in: pr, autoRotate: false, crop: e.crop)
                if !e.colour {
                    ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.15).cgColor); ctx.setLineWidth(0.4); ctx.stroke(pr)
                }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return variants.count
    }
}

extension CGFloat {
    func clamped(_ a: CGFloat, _ b: CGFloat) -> CGFloat { return Swift.min(b, Swift.max(a, self)) }
}

// MARK: - Scanner: foto di uno schizzo -> foglio dritto, senza ombre, fondo bianco, in scala

enum Scanner {
    static let kernel: CIColorKernel? = CIColorKernel(source: """
        kernel vec4 pulisci(__sample a, __sample b, float lo, float hi, float bn) {
            vec3 r = clamp(a.rgb / max(b.rgb, vec3(0.02)), 0.0, 1.0);
            float l = dot(r, vec3(0.299, 0.587, 0.114));
            vec3 c = clamp((r - vec3(lo)) / (hi - lo), 0.0, 1.0);
            float g = clamp((l - lo) / (hi - lo), 0.0, 1.0);
            return vec4(mix(c, vec3(g), bn), 1.0);
        }
        """)

    /// Restituisce la pagina pulita (CGImage) e se il foglio è stato trovato.
    static func clean(_ url: URL, colour: Bool) -> (CGImage, Bool)? {
        guard var img = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        // lato lungo massimo 4000 px
        let ext = img.extent
        let k = min(1, 4000 / max(ext.width, ext.height))
        if k < 1 { img = img.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        var found = false
        let req = VNDetectRectanglesRequest()
        req.minimumAspectRatio = 0.3; req.maximumObservations = 1; req.minimumSize = 0.25; req.quadratureTolerance = 35
        let h = VNImageRequestHandler(ciImage: img, options: [:])
        if (try? h.perform([req])) != nil, let o = req.results?.first as? VNRectangleObservation, o.confidence > 0.5 {
            let W = img.extent.width, H = img.extent.height
            func p(_ q: CGPoint) -> CIVector { CIVector(x: q.x * W, y: q.y * H) }
            if let f = CIFilter(name: "CIPerspectiveCorrection") {
                f.setValue(img, forKey: kCIInputImageKey)
                f.setValue(p(o.topLeft), forKey: "inputTopLeft"); f.setValue(p(o.topRight), forKey: "inputTopRight")
                f.setValue(p(o.bottomLeft), forKey: "inputBottomLeft"); f.setValue(p(o.bottomRight), forKey: "inputBottomRight")
                if let out = f.outputImage { img = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY)); found = true }
            }
        }
        // ombre: si divide per lo sfondo stimato con una sfocatura larga
        let rad = max(img.extent.width, img.extent.height) / 40
        let bg = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: rad]).cropped(to: img.extent)
        guard let kern = kernel,
              let out = kern.apply(extent: img.extent, arguments: [img, bg, 0.30, 0.90, colour ? 0.0 : 1.0]),
              let cg = CIContext(options: nil).createCGImage(out, from: img.extent) else { return nil }
        return (cg, found)
    }

    /// Ogni foto diventa una pagina del formato del foglio originale; salva anche un PNG con i dpi giusti per AutoCAD.
    static func build(_ urls: [URL], paper: String, colour: Bool, to out: URL) throws -> (Int, [String], URL) {
        let dir = Api.shared.baseDir.appendingPathComponent("Scansioni")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ctx = try Extra.newPDF(out)
        var n = 0
        var notes: [String] = []
        for u in urls {
            guard let cl = clean(u, colour: colour) else { notes.append("\(u.lastPathComponent): non leggibile"); continue }
            let (img, found) = cl
            if !found { notes.append("\(u.lastPathComponent): bordi del foglio non trovati, usata la foto intera") }
            let fm = Formats.size(paper) ?? (210, 297)
            let land = img.width > img.height
            let PW = land ? max(fm.0, fm.1) : min(fm.0, fm.1), PH = land ? min(fm.0, fm.1) : max(fm.0, fm.1)
            Extra.begin(ctx, PW, PH)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: CGFloat(PW) * MM, height: CGFloat(PH) * MM))
            ctx.endPDFPage()
            n += 1
            // PNG con risoluzione = pixel / pollici del foglio: in AutoCAD si inserisce già in scala
            let dpi = Double(img.width) / (PW / 25.4)
            let png = dir.appendingPathComponent(u.deletingPathExtension().lastPathComponent + "_scansione.png")
            if let d = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
                CGImageDestinationFinalize(d)
            }
        }
        ctx.closePDF()
        if n == 0 { throw LayoutError(message: notes.first ?? "nessuna foto leggibile") }
        return (n, notes, dir)
    }
}

// MARK: - X-Ray: struttura interna della pagina

final class XRay {
    var stack: [CGAffineTransform] = []
    var cur = CGAffineTransform.identity
    var res: [CGPDFDictionaryRef] = []
    var tm = CGAffineTransform.identity, tlm = CGAffineTransform.identity
    var fontSize: CGFloat = 0, fontName = "", leading: CGFloat = 0
    var images: [[String: Any]] = []
    var texts: [(CGPoint, CGFloat, String)] = []
    var fonts = Set<String>()
    var paths = 0
    var transparent: [CGRect] = []
    var alpha = false
    var depth = 0
    var csStack: [CGPDFContentStreamRef] = []
    var toMM: (CGPoint) -> CGPoint = { $0 }

    static func scan(_ page: PDFPage) -> [String: Any] {
        guard let cg = page.pageRef, let pd = cg.dictionary else { return [:] }
        let x = XRay()
        let dt = Composer.displayTransform(page)
        let db = page.bounds(for: .cropBox).applying(dt)
        let dh = db.height
        x.toMM = { p in let q = p.applying(dt); return CGPoint(x: (q.x - db.minX) / MM, y: (dh - (q.y - db.minY)) / MM) }
        var r: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(pd, "Resources", &r), let rr = r { x.res.append(rr) }
        let cs = CGPDFContentStreamCreateWithPage(cg)
        x.run(cs)
        CGPDFContentStreamRelease(cs)
        var out: [String: Any] = ["images": x.images, "paths": x.paths, "fonts": x.fonts.sorted(),
                                  "w": db.width / MM, "h": dh / MM]
        // testi: al massimo 1500 punti (campione regolare)
        let step = max(1, x.texts.count / 1500)
        out["texts"] = stride(from: 0, to: x.texts.count, by: step).map { i -> [String: Any] in
            let t = x.texts[i]; let p = x.toMM(t.0)
            return ["x": Double(p.x), "y": Double(p.y), "s": Double(t.1), "f": t.2]
        }
        out["ntexts"] = x.texts.count
        out["transp"] = x.transparent.map { b -> [Double] in
            let a = x.toMM(CGPoint(x: b.minX, y: b.minY)), c = x.toMM(CGPoint(x: b.maxX, y: b.maxY))
            return [Double(min(a.x, c.x)), Double(min(a.y, c.y)), Double(abs(c.x - a.x)), Double(abs(c.y - a.y))]
        }
        return out
    }

    static func me(_ i: UnsafeMutableRawPointer?) -> XRay { return Unmanaged<XRay>.fromOpaque(i!).takeUnretainedValue() }

    static func handleDo(_ s: CGPDFScannerRef, _ i: UnsafeMutableRawPointer?) {
            var name: UnsafePointer<Int8>?
            CGPDFScannerPopName(s, &name)
            let x = XRay.me(i)
            guard let n = name, let r = x.res.last else { return }
            var xd: CGPDFDictionaryRef?, st: CGPDFStreamRef?
            guard CGPDFDictionaryGetDictionary(r, "XObject", &xd), let xd = xd, CGPDFDictionaryGetStream(xd, n, &st), let st = st,
                  let d = CGPDFStreamGetDictionary(st) else { return }
            var sub: UnsafePointer<Int8>?
            CGPDFDictionaryGetName(d, "Subtype", &sub)
            let subtype = sub.map { String(cString: $0) } ?? ""
            if subtype == "Image" {
                var w: CGPDFInteger = 0, h: CGPDFInteger = 0
                CGPDFDictionaryGetInteger(d, "Width", &w); CGPDFDictionaryGetInteger(d, "Height", &h)
                let m = x.cur
                let ux = sqrt(m.a * m.a + m.b * m.b), uy = sqrt(m.c * m.c + m.d * m.d)
                let inW: CGFloat = max(ux / 72, 0.001), inH: CGFloat = max(uy / 72, 0.001)
                let dW: CGFloat = CGFloat(w) / inW, dH: CGFloat = CGFloat(h) / inH
                let dpi = Double(min(dW, dH))
                let b = CGRect(x: 0, y: 0, width: 1, height: 1).applying(m)
                let a = x.toMM(CGPoint(x: b.minX, y: b.minY)), c = x.toMM(CGPoint(x: b.maxX, y: b.maxY))
                var sm: CGPDFStreamRef?
                let mask = CGPDFDictionaryGetStream(d, "SMask", &sm)
                var e: [String: Any] = [:]
                e["x"] = Double(min(a.x, c.x)); e["y"] = Double(min(a.y, c.y))
                e["w"] = Double(abs(c.x - a.x)); e["h"] = Double(abs(c.y - a.y))
                e["px"] = "\(w)×\(h)"; e["dpi"] = Int(dpi.rounded()); e["mask"] = mask
                x.images.append(e)
                if mask || x.alpha { x.transparent.append(b) }
            } else if subtype == "Form", x.depth < 6 {
                var mtx: CGPDFArrayRef?
                let saved = x.cur
                if CGPDFDictionaryGetArray(d, "Matrix", &mtx), let a = mtx, CGPDFArrayGetCount(a) == 6 {
                    var v = [CGPDFReal](repeating: 0, count: 6)
                    for k in 0..<6 { CGPDFArrayGetNumber(a, k, &v[k]) }
                    x.cur = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(x.cur)
                }
                var fr: CGPDFDictionaryRef?
                let has = CGPDFDictionaryGetDictionary(d, "Resources", &fr)
                if has, let fr = fr { x.res.append(fr) }
                var g: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(d, "Group", &g), let g = g {
                    var gs: UnsafePointer<Int8>?
                    if CGPDFDictionaryGetName(g, "S", &gs), let q = gs, String(cString: q) == "Transparency", x.alpha {
                        var bb: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(d, "BBox", &bb), let bb = bb {
                            var v = [CGPDFReal](repeating: 0, count: 4)
                            for k in 0..<4 { CGPDFArrayGetNumber(bb, k, &v[k]) }
                            x.transparent.append(CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]).applying(x.cur))
                        }
                    }
                }
                x.depth += 1
                let cs2 = CGPDFContentStreamCreateWithStream(st, has ? fr! : r, x.csStack.last!)
                x.run(cs2)
                CGPDFContentStreamRelease(cs2)
                x.depth -= 1
                if has { _ = x.res.popLast() }
                x.cur = saved
            }
            }

    func run(_ cs: CGPDFContentStreamRef) {
        csStack.append(cs)
        defer { _ = csStack.popLast() }
        guard let table = CGPDFOperatorTableCreate() else { return }
        CGPDFOperatorTableSetCallback(table, "q") { _, i in let x = XRay.me(i); x.stack.append(x.cur) }
        CGPDFOperatorTableSetCallback(table, "Q") { _, i in let x = XRay.me(i); if let t = x.stack.popLast() { x.cur = t } }
        CGPDFOperatorTableSetCallback(table, "cm") { s, i in
            var v = [CGPDFReal](repeating: 0, count: 6)
            for k in (0..<6).reversed() { CGPDFScannerPopNumber(s, &v[k]) }
            let x = XRay.me(i); x.cur = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(x.cur)
        }
        for op in ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, i in XRay.me(i).paths += 1 }
        }
        CGPDFOperatorTableSetCallback(table, "BT") { _, i in let x = XRay.me(i); x.tm = .identity; x.tlm = .identity }
        CGPDFOperatorTableSetCallback(table, "Tf") { s, i in
            var size: CGPDFReal = 0; var name: UnsafePointer<Int8>?
            CGPDFScannerPopNumber(s, &size); CGPDFScannerPopName(s, &name)
            let x = XRay.me(i); x.fontSize = size
            if let n = name, let r = x.res.last {
                var fd: CGPDFDictionaryRef?, f: CGPDFDictionaryRef?, bn: UnsafePointer<Int8>?
                if CGPDFDictionaryGetDictionary(r, "Font", &fd), let fd = fd, CGPDFDictionaryGetDictionary(fd, n, &f), let f = f,
                   CGPDFDictionaryGetName(f, "BaseFont", &bn), let b = bn {
                    var nm = String(cString: b)
                    if let p = nm.firstIndex(of: "+"), nm.distance(from: nm.startIndex, to: p) == 6 { nm = String(nm[nm.index(after: p)...]) }
                    x.fontName = nm; x.fonts.insert(nm)
                }
            }
        }
        CGPDFOperatorTableSetCallback(table, "TL") { s, i in var v: CGPDFReal = 0; CGPDFScannerPopNumber(s, &v); XRay.me(i).leading = v }
        CGPDFOperatorTableSetCallback(table, "Tm") { s, i in
            var v = [CGPDFReal](repeating: 0, count: 6)
            for k in (0..<6).reversed() { CGPDFScannerPopNumber(s, &v[k]) }
            let x = XRay.me(i); x.tm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]); x.tlm = x.tm
        }
        let td: CGPDFOperatorCallback = { s, i in
            var tx: CGPDFReal = 0, ty: CGPDFReal = 0
            CGPDFScannerPopNumber(s, &ty); CGPDFScannerPopNumber(s, &tx)
            let x = XRay.me(i); x.tlm = CGAffineTransform(translationX: tx, y: ty).concatenating(x.tlm); x.tm = x.tlm
        }
        CGPDFOperatorTableSetCallback(table, "Td", td)
        CGPDFOperatorTableSetCallback(table, "TD", td)
        CGPDFOperatorTableSetCallback(table, "T*") { _, i in let x = XRay.me(i); x.tlm = CGAffineTransform(translationX: 0, y: -x.leading).concatenating(x.tlm); x.tm = x.tlm }
        let show: CGPDFOperatorCallback = { _, i in
            let x = XRay.me(i)
            let m = x.tm.concatenating(x.cur)
            let sz = x.fontSize * sqrt(m.c * m.c + m.d * m.d)
            x.texts.append((CGPoint.zero.applying(m), sz / MM, x.fontName))
        }
        for op in ["Tj", "TJ", "'", "\""] { CGPDFOperatorTableSetCallback(table, op, show) }
        CGPDFOperatorTableSetCallback(table, "gs") { s, i in
            var name: UnsafePointer<Int8>?
            CGPDFScannerPopName(s, &name)
            let x = XRay.me(i); x.alpha = false
            guard let n = name, let r = x.res.last else { return }
            var gd: CGPDFDictionaryRef?, g: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(r, "ExtGState", &gd), let gd = gd, CGPDFDictionaryGetDictionary(gd, n, &g), let g = g {
                var a: CGPDFReal = 1
                var o: CGPDFObjectRef?
                if CGPDFDictionaryGetNumber(g, "ca", &a), a < 0.999 { x.alpha = true }
                if CGPDFDictionaryGetObject(g, "SMask", &o), let oo = o, CGPDFObjectGetType(oo) == .dictionary { x.alpha = true }
            }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { s, i in XRay.handleDo(s, i) }
        let sc = CGPDFScannerCreate(cs, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(sc)
        CGPDFScannerRelease(sc)
        CGPDFOperatorTableRelease(table)
    }
}
