import Cocoa
import Quartz
import CoreImage

// MARK: - Luminosità, contrasto, saturazione

enum Adjust {
    /// Pagina (spazio della pagina, senza rotazione) trasformata in immagine e corretta con CIColorControls.
    static func image(_ page: PDFPage, _ cg: CGPDFPage, adj: [Double], maxPx: CGFloat = 7000, dpi: CGFloat = 200) -> CGImage? {
        let cb = page.bounds(for: .cropBox)
        var k = dpi / 72
        k = min(k, maxPx / max(cb.width, cb.height))
        let w = Int(cb.width * k), h = Int(cb.height * k)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -cb.minX, y: -cb.minY)
        Composer.drawPage(ctx, page, cg)
        guard let raw = ctx.makeImage() else { return nil }
        return apply(raw, adj)
    }

    static let ci = CIContext(options: nil)

    static func apply(_ img: CGImage, _ adj: [Double]) -> CGImage? {
        guard adj.count >= 2, let f = CIFilter(name: "CIColorControls") else { return img }
        f.setValue(CIImage(cgImage: img), forKey: kCIInputImageKey)
        f.setValue(adj[0], forKey: kCIInputBrightnessKey)       // -1…1, 0 = invariato
        f.setValue(adj[1], forKey: kCIInputContrastKey)         // 1 = invariato
        f.setValue(adj.count > 2 ? adj[2] : 1, forKey: kCIInputSaturationKey)
        guard let out = f.outputImage else { return img }
        return ci.createCGImage(out, from: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    }

    static func label(_ a: [Double]) -> String {
        let b = Int((a[0] * 100).rounded()), c = Int(((a[1] - 1) * 100).rounded())
        func sg(_ v: Int) -> String { v > 0 ? "+\(v)" : "\(v)" }
        return "Luminosità \(sg(b)) · Contrasto \(sg(c))"
    }
}

// MARK: - Fogli generati: varianti, rilegatura, origami

enum Extra {
    static func newPDF(_ url: URL) throws -> CGContext {
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw LayoutError(message: "impossibile creare il PDF") }
        return ctx
    }

    static func begin(_ ctx: CGContext, _ w: Double, _ h: Double) {
        var mb = CGRect(x: 0, y: 0, width: CGFloat(w) * MM, height: CGFloat(h) * MM)
        ctx.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &mb, length: MemoryLayout<CGRect>.size)] as CFDictionary)
    }

    /// Disegna la pagina (come appare) adattata nel rettangolo r (punti), ruotandola di 90° se ci sta meglio.
    static func drawFitted(_ ctx: CGContext, _ page: PDFPage, in r: CGRect, autoRotate: Bool = true, crop: CGRect? = nil) {
        guard let cg = page.pageRef else { return }
        let cb = page.bounds(for: .cropBox)
        let rot = ((page.rotation % 360) + 360) % 180 == 90
        var dw = rot ? cb.height : cb.width, dh = rot ? cb.width : cb.height
        var src = CGRect(x: 0, y: 0, width: dw, height: dh)
        if let c = crop { src = CGRect(x: c.minX * MM, y: dh - c.maxY * MM, width: c.width * MM, height: c.height * MM); dw = src.width; dh = src.height }
        let turn = autoRotate && ((dw > dh) != (r.width > r.height)) && abs(dw - dh) > 1
        let ew = turn ? dh : dw, eh = turn ? dw : dh
        let s = min(r.width / ew, r.height / eh)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: r.midX - ew * s / 2, y: r.midY - eh * s / 2, width: ew * s, height: eh * s))
        ctx.translateBy(x: r.midX, y: r.midY)
        if turn { ctx.rotate(by: .pi / 2) }
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -src.midX, y: -src.midY)
        ctx.concatenate(Composer.displayTransform(page))
        Composer.drawPage(ctx, page, cg)
        ctx.restoreGState()
    }

    static func text(_ ctx: CGContext, _ s: String, x: CGFloat, y: CGFloat, size: CGFloat, bold: Bool = false, center: Bool = false,
                     color: NSColor = .black) {
        let w = Composer.textWidth(s, size: size, bold: bold)
        Composer.drawText(ctx, s, at: CGPoint(x: center ? x - w / 2 : x, y: y), size: size, bold: bold, color: color)
    }

    // ---------- 3×3 varianti di luminosità e contrasto

    static func variants(_ f: LoadedPDF, page: Int, crop: CGRect?, format: String, to url: URL) throws -> [[Double]] {
        guard let p = f.doc.page(at: page), let cg = p.pageRef else { throw LayoutError(message: "pagina non trovata") }
        let fm = Formats.size(format) ?? (420, 297)
        let W = max(fm.0, fm.1), H = min(fm.0, fm.1)
        let ctx = try newPDF(url)
        begin(ctx, W, H)
        let bs = [-0.08, 0.0, 0.08], cs = [0.88, 1.0, 1.15]
        var list: [[Double]] = []
        let m: CGFloat = 10 * MM, top: CGFloat = 14 * MM, cap: CGFloat = 5 * MM, gap: CGFloat = 4 * MM
        let cw = (CGFloat(W) * MM - 2 * m - 2 * gap) / 3, ch = (CGFloat(H) * MM - m - top - 2 * gap) / 3 - cap
        text(ctx, "PROVA VARIANTI — \(f.name) p.\(page + 1)" + (crop != nil ? " (porzione)" : ""), x: m, y: CGFloat(H) * MM - 9 * MM, size: 11, bold: true)
        text(ctx, "Scegli la casella migliore e impostala sulla tavola in Print+", x: m, y: CGFloat(H) * MM - 13 * MM, size: 7.5)
        // un'immagine sola della zona, poi 9 correzioni
        let base = Adjust.image(p, cg, adj: [0, 1, 1], maxPx: 2400, dpi: 150)
        for (row, c) in cs.reversed().enumerated() {
            for (col, b) in bs.enumerated() {
                let a = [b, c, 1.0]
                list.append(a)
                let x = m + CGFloat(col) * (cw + gap)
                let y = m + CGFloat(2 - row) * (ch + cap + gap) + cap
                let r = CGRect(x: x, y: y, width: cw, height: ch)
                if let img = base, let adj = Adjust.apply(img, a) {
                    // immagine della pagina (senza rotazione) -> pagina temporanea per riusare il ritaglio
                    let tmp = NSImage(cgImage: adj, size: NSSize(width: p.bounds(for: .cropBox).width, height: p.bounds(for: .cropBox).height))
                    if let pp = PDFPage(image: tmp) {
                        pp.rotation = p.rotation
                        drawFitted(ctx, pp, in: r, autoRotate: false, crop: crop)
                    }
                }
                ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.3).cgColor); ctx.setLineWidth(0.5); ctx.stroke(r)
                text(ctx, "\(list.count). " + Adjust.label(a), x: x, y: y - cap + 1.2 * MM, size: 7, bold: b == 0 && c == 1)
            }
        }
        ctx.endPDFPage(); ctx.closePDF()
        return list
    }

    // ---------- rilegatura: copertina, separatori, pagine bianche, libretto

    struct BindPage { var page: PDFPage?; var crop: CGRect?; var kind: String; var title: String }

    static func binding(_ pages: [(LoadedPDF, Int, CGRect?)], o: [String: Any], to url: URL) throws -> Int {
        let fm = Formats.size(dstr(o["format"], "A4")) ?? (210, 297)
        let PW = min(fm.0, fm.1), PH = max(fm.0, fm.1)
        var seq: [BindPage] = []
        if dbool(o["cover"]) { seq.append(BindPage(page: nil, crop: nil, kind: "cover", title: dstr(o["title"]))) }
        var lastFile = ""
        let odd = dbool(o["odd"])
        for (f, i, crop) in pages {
            if f.id != lastFile {
                if dbool(o["dividers"]) {
                    if odd && seq.count % 2 == 1 { seq.append(BindPage(page: nil, crop: nil, kind: "blank", title: "")) }
                    seq.append(BindPage(page: nil, crop: nil, kind: "divider", title: f.name.replacingOccurrences(of: ".pdf", with: "")))
                }
                if odd && seq.count % 2 == 1 { seq.append(BindPage(page: nil, crop: nil, kind: "blank", title: "")) }
                lastFile = f.id
            }
            seq.append(BindPage(page: f.doc.page(at: i), crop: crop, kind: "page", title: ""))
        }
        if seq.isEmpty { throw LayoutError(message: "nessuna tavola selezionata") }
        let ctx = try newPDF(url)
        let pr = CGRect(x: 0, y: 0, width: CGFloat(PW) * MM, height: CGFloat(PH) * MM)
        let margin = CGFloat(dnum(o["margin"], 8)) * MM
        let logo = ImageSheet.logoImage(dstr(o["logo"]))
        let commessa = dstr(o["project"])
        func drawOne(_ b: BindPage, _ r: CGRect) {
            switch b.kind {
            case "page":
                if let p = b.page { drawFitted(ctx, p, in: r.insetBy(dx: margin, dy: margin), crop: b.crop) }
            case "cover":
                if let l = logo {
                    let w = r.width * 0.42, h = w * CGFloat(l.height) / CGFloat(l.width)
                    ctx.draw(l, in: CGRect(x: r.minX + r.width * 0.1, y: r.maxY - r.height * 0.12 - h, width: w, height: h))
                }
                text(ctx, b.title.isEmpty ? "Elaborati di progetto" : b.title, x: r.minX + r.width * 0.1, y: r.midY, size: r.width / 22, bold: true)
                if !commessa.isEmpty { text(ctx, commessa, x: r.minX + r.width * 0.1, y: r.midY - r.width / 14, size: r.width / 40) }
                let df = DateFormatter(); df.dateFormat = "dd/MM/yyyy"
                text(ctx, df.string(from: Date()) + "  ·  \(pages.count) tavole", x: r.minX + r.width * 0.1, y: r.minY + r.height * 0.08, size: r.width / 55)
            case "divider":
                ctx.setFillColor(NSColor(calibratedWhite: 0.11, alpha: 1).cgColor)
                ctx.fill(CGRect(x: r.maxX - r.width * 0.08, y: r.minY, width: r.width * 0.08, height: r.height))
                text(ctx, b.title, x: r.minX + r.width * 0.1, y: r.midY, size: r.width / 26, bold: true)
            default: break
            }
        }
        var n = 0
        if dbool(o["booklet"]) {
            while seq.count % 4 != 0 { seq.append(BindPage(page: nil, crop: nil, kind: "blank", title: "")) }
            let N = seq.count
            for i in 0..<(N / 4) {
                for side in 0..<2 {
                    let (l, rr) = side == 0 ? (N - 1 - 2 * i, 2 * i) : (2 * i + 1, N - 2 - 2 * i)
                    begin(ctx, PW * 2, PH)
                    drawOne(seq[l], pr)
                    drawOne(seq[rr], pr.offsetBy(dx: pr.width, dy: 0))
                    ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.25).cgColor); ctx.setLineWidth(0.3)
                    ctx.setLineDash(phase: 0, lengths: [2, 3])
                    ctx.move(to: CGPoint(x: pr.width, y: 0)); ctx.addLine(to: CGPoint(x: pr.width, y: 6 * MM))
                    ctx.move(to: CGPoint(x: pr.width, y: pr.height)); ctx.addLine(to: CGPoint(x: pr.width, y: pr.height - 6 * MM))
                    ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])
                    ctx.endPDFPage(); n += 1
                }
            }
        } else {
            for b in seq { begin(ctx, PW, PH); drawOne(b, pr); ctx.endPDFPage(); n += 1 }
        }
        ctx.closePDF()
        return n
    }

    // ---------- origami (tasto segreto)

    struct Crease { var a: CGPoint; var b: CGPoint; var valley: Bool }

    /// Pieghe in unità del foglio (0…1 in larghezza e altezza, origine in alto a sinistra) e passaggi.
    static func origami(_ model: String) -> (title: String, square: Bool, creases: [Crease], steps: [String]) {
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        let diag = [Crease(a: P(0, 0), b: P(1, 1), valley: true), Crease(a: P(1, 0), b: P(0, 1), valley: true)]
        let mid = [Crease(a: P(0.5, 0), b: P(0.5, 1), valley: false), Crease(a: P(0, 0.5), b: P(1, 0.5), valley: false)]
        switch model {
        case "aeroplano":
            // foglio A4 (210 × 297): unità in larghezza; y in unità della larghezza poi normalizzata
            let r: CGFloat = 297.0 / 210.0
            func Q(_ x: CGFloat, _ ymm: CGFloat) -> CGPoint { P(x, ymm / 210 / r) }
            var c: [Crease] = [Crease(a: Q(0.5, 0), b: Q(0.5, 297), valley: false)]
            c.append(Crease(a: Q(0.5, 0), b: Q(0, 105), valley: true))
            c.append(Crease(a: Q(0.5, 0), b: Q(1, 105), valley: true))
            c.append(Crease(a: Q(0.5, 0), b: Q(0, 253.5), valley: true))
            c.append(Crease(a: Q(0.5, 0), b: Q(1, 253.5), valley: true))
            c.append(Crease(a: Q(0.5, 0), b: Q(0, 43.5), valley: false))
            c.append(Crease(a: Q(0.5, 0), b: Q(1, 43.5), valley: false))
            c.append(Crease(a: Q(0.5 - 30.0 / 210, 0), b: Q(0.5 - 30.0 / 210, 297), valley: true))
            c.append(Crease(a: Q(0.5 + 30.0 / 210, 0), b: Q(0.5 + 30.0 / 210, 297), valley: true))
            return ("Aeroplano (freccia)", false, c, [
                "1. Piega a metà per il lungo e riapri.",
                "2. Porta i due angoli in alto sulla piega centrale.",
                "3. Porta di nuovo i lati obliqui sulla piega centrale.",
                "4. Piega a metà all'indietro, con le pieghe all'interno.",
                "5. Abbassa le ali lungo le linee a 3 cm dal centro, una per lato.",
                "6. Apri le ali in orizzontale e lancia dolcemente in avanti."])
        case "gru":
            return ("Gru", true, diag + mid, [
                "1. Lato colorato sotto: piega le diagonali a valle, le mediane a monte.",
                "2. Chiudi la base quadrata (base preliminare) seguendo le pieghe.",
                "3. Porta i lati inferiori dello strato davanti sulla linea centrale; ripeti dietro.",
                "4. Piega in giù il triangolo in alto, segna bene e riapri tutto il passo 3.",
                "5. Piega a petalo: solleva lo strato davanti lungo la piega del passo 4; ripeti dietro (base dell'uccello).",
                "6. Stringi le due punte in basso verso il centro, davanti e dietro.",
                "7. Ripiega all'interno le due punte verso l'alto: collo e coda.",
                "8. Piega a rovescio la testa e apri le ali tirandole delicatamente."])
        case "rana":
            return ("Rana saltatrice", false, [
                Crease(a: P(0, 0), b: P(1, 1.0 / 1.5), valley: true), Crease(a: P(1, 0), b: P(0, 1.0 / 1.5), valley: true),
                Crease(a: P(0, 0.5 / 1.5), b: P(1, 0.5 / 1.5), valley: false)], [
                "Foglio 2:3 (es. 15 × 22,5 cm, qui in proporzione).",
                "1. Nel quadrato in alto piega le due diagonali a valle e l'orizzontale a monte.",
                "2. Chiudi la parte alta a triangolo (base a bomba d'acqua).",
                "3. Porta le punte del triangolo verso l'alto: zampe anteriori.",
                "4. Piega i lati del rettangolo in basso verso il centro.",
                "5. Piega in su la parte bassa, poi la metà in giù a fisarmonica: è la molla.",
                "6. Gira la rana: premi il dorso e lascia scivolare il dito per farla saltare."])
        default: // barchetta
            return ("Barchetta", false, [
                Crease(a: P(0, 0.5), b: P(1, 0.5), valley: true),
                Crease(a: P(0.5, 0), b: P(0.5, 0.5), valley: false)], [
                "Foglio A4 in orizzontale.",
                "1. Piega a metà dall'alto verso il basso lungo la linea a valle.",
                "2. Segna il centro (linea a monte) e porta gli angoli in alto al centro.",
                "3. Ripiega in su le strisce in basso, una per lato: è il cappello.",
                "4. Apri dal basso e schiaccia a quadrato; piega in su le punte, una per lato.",
                "5. Apri di nuovo a quadrato, poi tira le punte in alto verso l'esterno.",
                "6. Apri il fondo a barchetta e sistemala."])
        }
    }

    static func origamiPDF(_ model: String, paper: String, to url: URL) throws {
        let o = origami(model)
        let fm = Formats.size(paper) ?? (210, 297)
        var W = min(fm.0, fm.1), H = max(fm.0, fm.1)
        if model == "barchetta" { swap(&W, &H) }
        let ctx = try newPDF(url)
        begin(ctx, W, H)
        let Wp = CGFloat(W) * MM, Hp = CGFloat(H) * MM
        // area del modello: il quadrato (gru), oppure il foglio intero
        var area = CGRect(x: 0, y: 0, width: Wp, height: Hp)
        if o.square { let s = min(Wp, Hp); area = CGRect(x: 0, y: Hp - s, width: s, height: s) }
        if model == "rana" { let h = min(Hp, Wp * 1.5), w = h / 1.5; area = CGRect(x: 0, y: Hp - h, width: w, height: h) }
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: area.minX + p.x * area.width, y: area.maxY - p.y * area.height) }
        ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.35).cgColor); ctx.setLineWidth(0.5)
        if o.square || model == "rana" { ctx.stroke(area) }
        for c in o.creases {
            ctx.setStrokeColor((c.valley ? NSColor(calibratedRed: 0.1, green: 0.35, blue: 0.85, alpha: 1)
                                         : NSColor(calibratedRed: 0.85, green: 0.25, blue: 0.15, alpha: 1)).cgColor)
            ctx.setLineWidth(0.9)
            ctx.setLineDash(phase: 0, lengths: c.valley ? [6, 4] : [8, 3, 1.5, 3])
            ctx.move(to: map(c.a)); ctx.addLine(to: map(c.b)); ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
        // passaggi: sotto il quadrato, oppure sul retro (seconda pagina)
        let free = area.minY - 8 * MM
        func steps(_ y0: CGFloat) {
            var y = y0
            text(ctx, "ORIGAMI — " + o.title.uppercased(), x: 12 * MM, y: y, size: 13, bold: true); y -= 7 * MM
            text(ctx, "- - -  piega a valle (verso di te)        - · -  piega a monte (all'indietro)", x: 12 * MM, y: y, size: 8); y -= 8 * MM
            for s in o.steps { text(ctx, s, x: 12 * MM, y: y, size: 9.5); y -= 6 * MM }
            text(ctx, "Print+ · tasto origami", x: 12 * MM, y: 8 * MM, size: 6.5, color: .gray)
        }
        if free > CGFloat(o.steps.count + 4) * 6 * MM { steps(free); ctx.endPDFPage() }
        else { ctx.endPDFPage(); begin(ctx, W, H); steps(Hp - 20 * MM); ctx.endPDFPage() }
        ctx.closePDF()
    }

    // ---------- foglio composto -> PNG per l'anteprima reale e la piegatura 3D

    static func png(fromPDF url: URL, maxPx: CGFloat) -> String? {
        guard let doc = PDFDocument(url: url), let p = doc.page(at: 0) else { return nil }
        let b = p.bounds(for: .mediaBox)
        let k = maxPx / max(b.width, b.height)
        let img = p.thumbnail(of: NSSize(width: b.width * k, height: b.height * k), for: .mediaBox)
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let d = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return nil }
        return "data:image/jpeg;base64," + d.base64EncodedString()
    }
}
