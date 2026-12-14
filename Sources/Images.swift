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
}
