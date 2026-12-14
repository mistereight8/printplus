import Cocoa

/// Impaginazione di immagini (JPG, PNG, TIFF, HEIC…) in un PDF: N per pagina su un formato A.
enum ImageSheet {
    static let extensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "gif", "bmp", "webp"]

    static func isImage(_ u: URL) -> Bool { return extensions.contains(u.pathExtension.lowercased()) }

    struct Options {
        var perPage = 4
        var format = "A4"
        var orient = "auto"       // auto | verticale | orizzontale
        var margin = 10.0         // mm
        var gap = 5.0             // mm
        var captions = true
        var template = "griglia"  // griglia | presentazione | cartiglio
        var title = ""
        var project = ""
        var logo = "Logo-signorotto"
    }

    /// Righe e colonne per n immagini nella pagina w×h: sceglie la griglia che fa venire le immagini più grandi.
    static func grid(_ n: Int, pageW: Double, pageH: Double, aspects: [Double], o: Options) -> (cols: Int, rows: Int, score: Double) {
        var best = (1, n, -1.0)
        let cap = o.captions ? 6.0 : 0.0
        for cols in 1...max(1, n) {
            let rows = Int(ceil(Double(n) / Double(cols)))
            if (cols - 1) * rows >= n { continue }       // colonne inutili
            let cw = (pageW - 2 * o.margin - Double(cols - 1) * o.gap) / Double(cols)
            let ch = (pageH - 2 * o.margin - Double(rows - 1) * o.gap) / Double(rows) - cap
            guard cw > 5, ch > 5 else { continue }
            var score = 0.0
            for a in aspects.isEmpty ? [1.5] : aspects {
                let w = min(cw, ch * a), h = w / a
                score += w * h
            }
            if score > best.2 { best = (cols, rows, score) }
        }
        return best
    }

    static func load(_ u: URL) -> CGImage? {
        guard let img = NSImage(contentsOf: u) else { return nil }
        var r = NSRect(origin: .zero, size: img.size)
        return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }

    static func build(_ urls: [URL], _ o: Options, to out: URL) throws -> Int {
        if o.template == "presentazione" || o.template == "cartiglio" { return try buildTemplate(urls, o, to: out) }
        if o.template == "reale" { return try buildReal(urls, to: out) }
        guard let f = Formats.size(o.format) else { throw LayoutError(message: "formato non valido") }
        let imgs: [(URL, CGImage)] = urls.compactMap { u in load(u).map { (u, $0) } }
        guard !imgs.isEmpty else { throw LayoutError(message: "nessuna immagine leggibile") }
        let n = max(1, min(o.perPage, imgs.count))
        let aspects = imgs.prefix(n).map { Double($0.1.width) / Double(max(1, $0.1.height)) }

        // orientamento: automatico = quello in cui le immagini vengono più grandi
        let portrait = (f.0, f.1), landscape = (f.1, f.0)
        var page = portrait
        if o.orient == "orizzontale" {
            page = landscape
        } else if o.orient == "auto" {
            let gp = grid(n, pageW: portrait.0, pageH: portrait.1, aspects: aspects, o: o)
            let gl = grid(n, pageW: landscape.0, pageH: landscape.1, aspects: aspects, o: o)
            if gl.score > gp.score { page = landscape }
        }
        let g = grid(n, pageW: page.0, pageH: page.1, aspects: aspects, o: o)
        let cap = o.captions ? 6.0 : 0.0
        let cw = (page.0 - 2 * o.margin - Double(g.cols - 1) * o.gap) / Double(g.cols)
        let chTot = (page.1 - 2 * o.margin - Double(g.rows - 1) * o.gap) / Double(g.rows)
        let ch = chTot - cap

        let W = CGFloat(page.0) * MM, H = CGFloat(page.1) * MM
        var box = CGRect(x: 0, y: 0, width: W, height: H)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else {
            throw LayoutError(message: "impossibile creare il PDF")
        }
        var pages = 0
        var i = 0
        while i < imgs.count {
            ctx.beginPDFPage(nil)
            pages += 1
            for k in 0..<(g.cols * g.rows) {
                guard i < imgs.count else { break }
                let (u, im) = imgs[i]
                i += 1
                let col = k % g.cols, row = k / g.cols
                let x0 = o.margin + Double(col) * (cw + o.gap)
                let yTop = o.margin + Double(row) * (chTot + o.gap)        // dall'alto
                let a = Double(im.width) / Double(max(1, im.height))
                let w = min(cw, ch * a), h = w / a
                let x = x0 + (cw - w) / 2
                let y = yTop + (ch - h) / 2
                let rect = CGRect(x: CGFloat(x) * MM, y: H - CGFloat(y + h) * MM, width: CGFloat(w) * MM, height: CGFloat(h) * MM)
                ctx.interpolationQuality = .high
                ctx.draw(im, in: rect)
                if o.captions {
                    var name = u.deletingPathExtension().lastPathComponent
                    if name.count > 60 { name = String(name.prefix(57)) + "…" }
                    let font = NSFont(name: "Helvetica", size: 8) ?? NSFont.systemFont(ofSize: 8)
                    let tw = (name as NSString).size(withAttributes: [.font: font]).width
                    let tx = CGFloat(x0 + cw / 2) * MM - tw / 2
                    let ty = H - CGFloat(yTop + ch + 4.2) * MM
                    Composer.drawText(ctx, name, at: CGPoint(x: max(CGFloat(o.margin) * MM, tx), y: ty), size: 8)
                }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return pages
    }

    /// Dimensione reale: ogni immagine su una pagina grande quanto lei, secondo i DPI salvati nel file (TIFF, JPEG…).
    static func buildReal(_ urls: [URL], to out: URL) throws -> Int {
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw LayoutError(message: "impossibile creare il PDF") }
        var n = 0
        for u in urls {
            guard let img = NSImage(contentsOf: u), let rep = img.representations.first else { continue }
            var r = NSRect(origin: .zero, size: img.size)
            guard let cg = img.cgImage(forProposedRect: &r, context: nil, hints: nil) else { continue }
            // dimensione in punti = pixel / dpi * 72 (se il file non indica i DPI, macOS usa 72)
            var size = rep.size
            if size.width < 1 || size.height < 1 { size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh) }
            var mb = CGRect(origin: .zero, size: size)
            let info = [kCGPDFContextMediaBox as String: NSData(bytes: &mb, length: MemoryLayout<CGRect>.size)]
            ctx.beginPDFPage(info as CFDictionary)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: mb)
            ctx.endPDFPage()
            n += 1
        }
        ctx.closePDF()
        if n == 0 { throw LayoutError(message: "nessuna immagine leggibile") }
        return n
    }

    // MARK: - Modelli di presentazione (stile Hyper+: bianco e nero, filetti sottili, Helvetica Neue)

    static let studioNames = ["Logo-signorotto": "Signorotto + Partners", "Logo-superconnective": "Super Connective",
                              "Logo-eightoclock": "eight o' clock"]

    static func logoImage(_ name: String) -> CGImage? {
        guard !name.isEmpty, name != "none", let img = Bundle.main.image(forResource: name) else { return nil }
        var r = NSRect(origin: .zero, size: img.size)
        return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }

    static func font(_ size: CGFloat, medium: Bool = false) -> NSFont {
        return NSFont(name: medium ? "HelveticaNeue-Medium" : "HelveticaNeue", size: size)
            ?? (medium ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size))
    }

    /// Testo con la linea di base a y (coordinate PDF, origine in basso).
    static func text(_ ctx: CGContext, _ s: String, x: CGFloat, y: CGFloat, size: CGFloat, medium: Bool = false,
                     gray: CGFloat = 0, kern: CGFloat = 0, right: Bool = false, maxW: CGFloat = 0) {
        var str = s
        let attrs: [NSAttributedString.Key: Any] = [.font: font(size, medium: medium), .kern: kern,
                                                    .foregroundColor: NSColor(calibratedWhite: gray, alpha: 1)]
        if maxW > 0 {
            while str.count > 3 && (str as NSString).size(withAttributes: attrs).width > maxW { str = String(str.dropLast(2)) + "…" }
        }
        let w = (str as NSString).size(withAttributes: attrs).width
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        (str as NSString).draw(at: NSPoint(x: right ? x - w : x, y: y - size * 0.22), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func rule(_ ctx: CGContext, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, w: CGFloat = 0.5) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(w)
        ctx.move(to: CGPoint(x: x0, y: y0)); ctx.addLine(to: CGPoint(x: x1, y: y1)); ctx.strokePath()
        ctx.restoreGState()
    }

    /// Immagine adattata nel riquadro (coordinate PDF), con didascalia facoltativa sotto.
    static func fit(_ ctx: CGContext, _ im: CGImage, in r: CGRect, caption: String?, capSize: CGFloat) {
        var box = r
        if caption != nil { box.origin.y += capSize * 1.9; box.size.height -= capSize * 1.9 }
        let a = CGFloat(im.width) / CGFloat(max(1, im.height))
        let w = min(box.width, box.height * a), h = w / a
        let dst = CGRect(x: box.minX + (box.width - w) / 2, y: box.minY + (box.height - h) / 2, width: w, height: h)
        ctx.interpolationQuality = .high
        ctx.draw(im, in: dst)
        if let c = caption { text(ctx, c, x: dst.minX, y: r.minY + capSize * 0.6, size: capSize, gray: 0.35, maxW: r.width) }
    }

    static func buildTemplate(_ urls: [URL], _ o: Options, to out: URL) throws -> Int {
        guard let f = Formats.size(o.format) else { throw LayoutError(message: "formato non valido") }
        let imgs: [(URL, CGImage)] = urls.compactMap { u in load(u).map { (u, $0) } }
        guard !imgs.isEmpty else { throw LayoutError(message: "nessuna immagine leggibile") }
        let landscape = o.orient != "verticale"
        let Wmm = landscape ? f.1 : f.0, Hmm = landscape ? f.0 : f.1
        let W = CGFloat(Wmm) * MM, H = CGFloat(Hmm) * MM
        let k = CGFloat(min(Wmm, Hmm) / 297.0)            // 1 = A3
        let M = CGFloat(max(o.margin, 10)) * MM
        let g = CGFloat(o.gap) * MM * max(1, k * 0.8)
        let cap: CGFloat = 7.5 * max(1, k * 0.85)
        let logo = logoImage(o.logo)
        let df = DateFormatter(); df.locale = Locale(identifier: "it_IT"); df.dateFormat = "d MMMM yyyy"
        let date = df.string(from: Date())
        let studio = studioNames[o.logo] ?? ""

        // immagini per pagina
        let per: Int = o.template == "presentazione" ? 5 : max(1, o.perPage)
        let pages = Int(ceil(Double(imgs.count) / Double(per)))

        var box = CGRect(x: 0, y: 0, width: W, height: H)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw LayoutError(message: "impossibile creare il PDF") }
        for pg in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(box)
            let chunk = Array(imgs[(pg * per)..<min(imgs.count, (pg + 1) * per)])
            var area: CGRect

            if o.template == "presentazione" {
                // intestazione: logo, titolo, progetto e data; filetto; piè di pagina
                let headH = 30 * k * MM / 2.2 + 14 * k
                let top = H - M
                if let l = logo {
                    let lh = 5.2 * k * MM
                    let lw = lh * CGFloat(l.width) / CGFloat(max(1, l.height))
                    ctx.draw(l, in: CGRect(x: M, y: top - lh, width: lw, height: lh))
                }
                let tsize = 20 * k
                text(ctx, o.title.isEmpty ? "Tavola di presentazione" : o.title, x: M, y: top - headH + tsize * 0.35, size: tsize, medium: true, maxW: W * 0.62)
                text(ctx, o.project.uppercased(), x: W - M, y: top - 4 * k, size: 8.5 * k, gray: 0.35, kern: 1.1 * k, right: true, maxW: W * 0.34)
                text(ctx, date.uppercased(), x: W - M, y: top - 4 * k - 13 * k, size: 8.5 * k, gray: 0.35, kern: 1.1 * k, right: true)
                let ruleY = top - headH - 8 * k
                rule(ctx, M, ruleY, W - M, ruleY, w: 0.6)
                let footY = M + 9 * k
                rule(ctx, M, footY, W - M, footY, w: 0.4)
                text(ctx, studio.uppercased(), x: M, y: M + 1 * k, size: 7 * k, gray: 0.35, kern: 1.2 * k)
                text(ctx, "\(pg + 1) / \(pages)", x: W - M, y: M + 1 * k, size: 7 * k, gray: 0.35, right: true)
                area = CGRect(x: M, y: footY + g, width: W - 2 * M, height: ruleY - g - (footY + g))

                // una grande a sinistra, le altre in colonna a destra
                if chunk.count == 1 {
                    fit(ctx, chunk[0].1, in: area, caption: o.captions ? chunk[0].0.deletingPathExtension().lastPathComponent : nil, capSize: cap)
                } else {
                    let bigW = (area.width - g) * 0.66
                    fit(ctx, chunk[0].1, in: CGRect(x: area.minX, y: area.minY, width: bigW, height: area.height),
                        caption: o.captions ? chunk[0].0.deletingPathExtension().lastPathComponent : nil, capSize: cap)
                    let rest = Array(chunk.dropFirst())
                    let n = CGFloat(rest.count)
                    let ch = (area.height - g * (n - 1)) / n
                    for (i, it) in rest.enumerated() {
                        let r = CGRect(x: area.minX + bigW + g, y: area.maxY - CGFloat(i + 1) * ch - CGFloat(i) * g,
                                       width: area.width - bigW - g, height: ch)
                        fit(ctx, it.1, in: r, caption: o.captions ? it.0.deletingPathExtension().lastPathComponent : nil, capSize: cap)
                    }
                }
            } else {
                // cartiglio verticale a destra, come nelle tavole di progetto
                let bandW = max(55 * MM, W * 0.2)
                let bx = W - M - bandW
                ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(0.8)
                ctx.stroke(CGRect(x: M, y: M, width: W - 2 * M, height: H - 2 * M))
                rule(ctx, bx, M, bx, H - M, w: 0.8)
                var y = H - M - 6 * k * MM
                if let l = logo {
                    let lh = 4.5 * k * MM
                    var lw = lh * CGFloat(l.width) / CGFloat(max(1, l.height))
                    var lh2 = lh
                    if lw > bandW - 12 * MM { lw = bandW - 12 * MM; lh2 = lw * CGFloat(l.height) / CGFloat(max(1, l.width)) }
                    ctx.draw(l, in: CGRect(x: bx + 6 * MM, y: y - lh2, width: lw, height: lh2))
                    y -= lh2 + 8 * k * MM
                }
                func field(_ label: String, _ value: String, big: Bool = false) {
                    rule(ctx, bx, y, W - M, y, w: 0.4)
                    text(ctx, label, x: bx + 6 * MM, y: y - 11 * k, size: 6.5 * k, gray: 0.4, kern: 1.2 * k)
                    let vs = big ? 13 * k : 9.5 * k
                    text(ctx, value, x: bx + 6 * MM, y: y - 11 * k - vs * 1.5, size: vs, medium: big, maxW: bandW - 12 * MM)
                    y -= 11 * k + vs * 1.5 + 12 * k
                }
                field("PROGETTO", o.project.isEmpty ? "—" : o.project)
                field("TAVOLA", o.title.isEmpty ? "Tavola di presentazione" : o.title, big: true)
                field("DATA", date)
                field("SCALA", "—")
                field("TAV.", "\(pg + 1) / \(pages)")
                if !studio.isEmpty {
                    text(ctx, studio.uppercased(), x: bx + 6 * MM, y: M + 8 * k, size: 6.5 * k, gray: 0.4, kern: 1.2 * k, maxW: bandW - 12 * MM)
                }
                area = CGRect(x: M + g, y: M + g, width: bx - M - 2 * g, height: H - 2 * M - 2 * g)
                let n = chunk.count
                let aspects = chunk.map { Double($0.1.width) / Double(max(1, $0.1.height)) }
                var go = o; go.margin = 0; go.gap = Double(g / MM); go.captions = o.captions
                let gr = grid(n, pageW: Double(area.width / MM), pageH: Double(area.height / MM), aspects: aspects, o: go)
                let cw = (area.width - CGFloat(gr.cols - 1) * g) / CGFloat(gr.cols)
                let chh = (area.height - CGFloat(gr.rows - 1) * g) / CGFloat(gr.rows)
                for (i, it) in chunk.enumerated() {
                    let c = i % gr.cols, r = i / gr.cols
                    let rect = CGRect(x: area.minX + CGFloat(c) * (cw + g), y: area.maxY - CGFloat(r + 1) * chh - CGFloat(r) * g, width: cw, height: chh)
                    fit(ctx, it.1, in: rect, caption: o.captions ? it.0.deletingPathExtension().lastPathComponent : nil, capSize: cap)
                }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return pages
    }
}
