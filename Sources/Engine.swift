import Cocoa
import Quartz

/// Punti tipografici per millimetro.
let MM: CGFloat = 72.0 / 25.4

// MARK: - Formati

enum Formats {
    static let tolerance = 3.0
    /// nome, lato corto, lato lungo (mm)
    static let list: [(String, Double, Double)] = [
        ("A0", 841, 1189), ("A1", 594, 841), ("A2", 420, 594), ("A3", 297, 420), ("A4", 210, 297),
        ("B1", 707, 1000), ("B2", 500, 707), ("B3", 353, 500),
        ("A0+", 914, 1292), ("A1+", 610, 914), ("2A0", 1189, 1682), ("A3+", 329, 483),
    ]

    static func size(_ name: String) -> (Double, Double)? {
        for f in list where f.0 == name { return (f.1, f.2) }
        return nil
    }

    static func classify(_ w: Double, _ h: Double) -> String {
        let a = min(w, h), b = max(w, h)
        for f in list where abs(a - f.1) <= tolerance && abs(b - f.2) <= tolerance { return f.0 }
        return "non UNI"
    }
}

// MARK: - Valori da JSON

func dnum(_ v: Any?, _ def: Double = 0) -> Double {
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String, let d = Double(s.replacingOccurrences(of: ",", with: ".")) { return d }
    return def
}

func dbool(_ v: Any?) -> Bool {
    if let n = v as? NSNumber { return n.boolValue }
    if let s = v as? String { return s == "1" || s == "true" }
    return false
}

func dstr(_ v: Any?, _ def: String = "") -> String {
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return def
}

func r1(_ x: Double) -> Double { return (x * 10).rounded() / 10 }
func r2(_ x: Double) -> Double { return (x * 100).rounded() / 100 }
func r3(_ x: Double) -> Double { return (x * 1000).rounded() / 1000 }

// MARK: - File PDF caricati

final class LoadedPDF {
    let id: String
    let url: URL
    var name: String
    let doc: PDFDocument
    /// dimensioni "come appare" (rotazione della pagina applicata), mm
    var pages: [(w: Double, h: Double, fmt: String)] = []

    var origin: URL? = nil      // file originale, se è stata caricata una copia corretta
    init?(url: URL) {
        guard let d = PDFDocument(url: url), d.pageCount > 0 else { return nil }
        id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        self.url = url
        doc = d
        name = url.deletingPathExtension().lastPathComponent
        for i in 0..<d.pageCount {
            guard let p = d.page(at: i) else { continue }
            let b = p.bounds(for: .cropBox)
            var w = Double(b.width / MM), h = Double(b.height / MM)
            if ((p.rotation % 360) + 360) % 180 == 90 { swap(&w, &h) }
            pages.append((r1(w), r1(h), Formats.classify(w, h)))
        }
    }
}

// MARK: - Impaginazione

struct Piece {
    var ref: String
    var bw: Double
    var bh: Double
    var copies: Int
    var name: String
}

struct Place {
    var ref: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var rot: Bool
    var clip: CGRect? = nil     // piastrellatura: parte visibile sul foglio (mm, dall'alto)
    var tile: String = ""       // piastrellatura: "riga 1/2 · colonna 2/3"
    var tileEdges: [String] = [] // lati con sovrapposizione: "l","r","t","b"
}

struct Sheet {
    var across: Double
    var length: Double
    var copies: Int
    var places: [Place]
    var paper: String = ""      // stampanti a fogli: A4, A3, A3+
}

/// Come la tavola sta nel suo riquadro: scala e scostamento del contenuto (mm).
/// Tratto di evidenziatore (mm della pagina, origine in alto a sinistra)
struct Mark { var keep: Bool; var width: Double; var pts: [CGPoint]; var rect: Bool = false }
/// Nuvola di revisione (mm della pagina) con la lettera
struct Cloud { var r: CGRect; var rev: String }

struct Ref {
    var file: LoadedPDF
    var page: Int
    var w: Double          // dimensioni "come appare" prima della rotazione manuale
    var h: Double
    var fmt: String
    var urot: Int
    var mh: Bool
    var mv: Bool
    var bw: Double         // riquadro occupato
    var bh: Double
    var s: Double
    var ox: Double
    var oy: Double
    var scale: String = "100"   // scelta di scala (per il timbro)
    var pw: Double = 0          // pagina intera "come appare" (mm)
    var ph: Double = 0
    var crop: CGRect? = nil     // porzione da stampare (mm dalla pagina, origine in alto a sinistra)
    var details: [Detail] = []  // dettagli ingranditi a lente
    var fold: Bool = false      // segni di piega A4
    var number: String = ""     // numerazione "Tav. 3/12"
    var adj: [Double] = []      // luminosità, contrasto, saturazione (vuoto = nessuna correzione)
    var raster: Bool = false    // stampa come immagine: appiattisce trasparenze e fusioni
    var reg: CGRect? = nil      // stampa sostitutiva: zona da sostituire (mm pagina); il resto della porzione è sovrapposizione
    var zones: [CGRect] = []    // stampa selettiva: solo queste zone a colori, il resto in grigio
    var dscale: Double = 0      // scala del disegno nel PDF (1:N), se indicata
    var marks: [Mark] = []      // evidenziatore: tratti «stampa solo qui» e «non stampare»
    var clouds: [Cloud] = []    // nuvole di revisione

    /// Scala di stampa 1:N, se nota
    var printScale: Double {
        if scale.hasPrefix("arch:") || scale.hasPrefix("cal:") {
            let p = scale.split(separator: ":")
            if p.count == 3 { return Double(scale.hasPrefix("arch:") ? p[2] : p[1]) ?? 0 }
        }
        return dscale > 0 && s > 0 ? dscale / s : 0
    }
}

/// Dettaglio a lente: cerchio (cx, cy, r) della pagina ingrandito k volte con centro in (tx, ty). Misure in mm dalla pagina.
struct Detail {
    var cx: Double, cy: Double, r: Double, k: Double, tx: Double, ty: Double
}

struct LayoutError: Error { let message: String }

enum Layout {
    /// Riquadro occupato dalla tavola. scale: "100" | "pct:NN" | "fit:A3"
    static func effective(_ w0: Double, _ h0: Double, scale: String, urot: Int)
        -> (bw: Double, bh: Double, s: Double, ox: Double, oy: Double) {
        var w = w0, h = h0
        if urot % 180 == 90 { swap(&w, &h) }
        if scale.hasPrefix("cal:") {    // calibrata con due punti: cal:<1:N>:<fattore>
            let p = scale.split(separator: ":")
            if p.count == 3, let f = Double(p[2]), f > 0 { return (w * f, h * f, f, 0, 0) }
        }
        if scale.hasPrefix("arch:") {   // scala architettonica arch:100:200 = da 1:100 a 1:200
            let p = scale.split(separator: ":")
            if p.count == 3, let a = Double(p[1]), let b = Double(p[2]), a > 0, b > 0 {
                let s = a / b
                return (w * s, h * s, s, 0, 0)
            }
        }
        if scale.hasPrefix("pct:") {
            let s = max(1.0, dnum(String(scale.dropFirst(4)), 100)) / 100.0
            return (w * s, h * s, s, 0, 0)
        }
        if scale.hasPrefix("fit:"), let f = Formats.size(String(scale.dropFirst(4))) {
            let (tw, th) = w > h ? (f.1, f.0) : (f.0, f.1)
            let s = min(tw / w, th / h)
            return (tw, th, s, (tw - w * s) / 2, (th - h * s) / 2)
        }
        return (w, h, 1, 0, 0)
    }

    /// Stampanti a fogli: formato di carta (verticale) e scala per far stare la tavola nell'area stampabile.
    static func sheetPaper(_ bw: Double, _ bh: Double, paper: String, margin m: Double) -> (name: String, w: Double, h: Double, s: Double) {
        let names = paper == "auto" || paper.isEmpty ? ["A4", "A3"] : [paper]
        let short = min(bw, bh), long = max(bw, bh)
        for n in names {
            guard let f = Formats.size(n) else { continue }
            if short <= f.0 - 2 * m + 0.01 && long <= f.1 - 2 * m + 0.01 { return (n, f.0, f.1, 1) }
        }
        let n = names.last!, f = Formats.size(n) ?? (297, 420)
        return (n, f.0, f.1, min(1, min((f.0 - 2 * m) / short, (f.1 - 2 * m) / long)))
    }

    /// Griglia per N pagine su un foglio verticale.
    static func nupGrid(_ n: Int) -> (Int, Int) {
        switch n {
        case 2: return (1, 2)
        case 4: return (2, 2)
        case 6: return (2, 3)
        case 8: return (2, 4)
        case 9: return (3, 3)
        case 16: return (4, 4)
        default: return (1, max(1, n))
        }
    }

    static func nupCell(_ paper: String, _ n: Int, margin m: Double) -> (w: Double, h: Double) {
        let f = Formats.size(paper) ?? (210, 297)
        let (c, r) = nupGrid(n)
        return ((f.0 - 2 * m - Double(c - 1) * 4) / Double(c), (f.1 - 2 * m - Double(r - 1) * 4) / Double(r))
    }

    static func layout(_ pieces: [Piece], _ st: [String: Any]) throws -> [Sheet] {
        if dstr(st["ptype"]) == "fogli" {
            let m = dnum(st["sheet_margin"], 5), paper = dstr(st["paper"], "auto")
            let nup = Int(dnum(st["nup"], 1))
            if nup > 1 {
                // più pagine per foglio, nell'ordine del documento
                let pname = paper == "auto" || paper.isEmpty ? "A4" : paper
                let f = Formats.size(pname) ?? (210, 297)
                let (cols, rows) = nupGrid(nup)
                let c = nupCell(pname, nup, margin: m)
                // copie tutte uguali: il set si stampa una volta e le copie le fa la stampante, fascicolate
                let same = Set(pieces.map { $0.copies }).count == 1
                let setCopies = same ? max(1, pieces.first?.copies ?? 1) : 1
                var all: [Piece] = []
                for p in pieces { for _ in 0..<(same ? 1 : max(1, p.copies)) { all.append(p) } }
                var sheets: [Sheet] = []
                var i = 0
                while i < all.count {
                    var places: [Place] = []
                    for k in 0..<(cols * rows) where i < all.count {
                        let p = all[i]; i += 1
                        let cellLand = c.w > c.h
                        let rot = (p.bw > p.bh + 0.01) != cellLand
                        let pw = rot ? p.bh : p.bw, ph = rot ? p.bw : p.bh
                        let cx = m + Double(k % cols) * (c.w + 4), cy = m + Double(k / cols) * (c.h + 4)
                        places.append(Place(ref: p.ref, x: cx + (c.w - pw) / 2, y: cy + (c.h - ph) / 2, w: pw, h: ph, rot: rot))
                    }
                    sheets.append(Sheet(across: f.0, length: f.1, copies: setCopies, places: places, paper: pname))
                }
                return sheets
            }
            let tiling = dbool(st["tile"])
            let ov = max(0, dnum(st["overlap"], 10))
            var out: [Sheet] = []
            for p in pieces {
                let fits = sheetPaper(p.bw, p.bh, paper: paper, margin: m).s >= 0.999
                if tiling && !fits {
                    // piastrellatura al 100%: la tavola viene divisa su più fogli con sovrapposizione
                    let pname = paper == "auto" || paper.isEmpty ? "A3" : paper
                    let f = Formats.size(pname) ?? (297, 420)
                    let aw = f.0 - 2 * m, ah = f.1 - 2 * m
                    func count(_ pw: Double, _ ph: Double) -> (Int, Int) {
                        return (max(1, Int(ceil((pw - ov) / (aw - ov) - 1e-6))), max(1, Int(ceil((ph - ov) / (ah - ov) - 1e-6))))
                    }
                    let c0 = count(p.bw, p.bh), c1 = count(p.bh, p.bw)
                    let rot = c1.0 * c1.1 < c0.0 * c0.1
                    let pw = rot ? p.bh : p.bw, ph = rot ? p.bw : p.bh
                    let (cols, rows) = rot ? c1 : c0
                    for r in 0..<rows {
                        for c in 0..<cols {
                            let tx = Double(c) * (aw - ov), ty = Double(r) * (ah - ov)
                            var edges: [String] = []
                            if c > 0 { edges.append("l") }
                            if c < cols - 1 { edges.append("r") }
                            if r > 0 { edges.append("t") }
                            if r < rows - 1 { edges.append("b") }
                            let clip = CGRect(x: m, y: m, width: min(aw, pw - tx), height: min(ah, ph - ty))
                            out.append(Sheet(across: f.0, length: f.1, copies: p.copies,
                                             places: [Place(ref: p.ref, x: m - tx, y: m - ty, w: pw, h: ph, rot: rot, clip: clip,
                                                            tile: "riga \(r + 1)/\(rows) · colonna \(c + 1)/\(cols)", tileEdges: edges)],
                                             paper: pname))
                        }
                    }
                    continue
                }
                let sp = sheetPaper(p.bw, p.bh, paper: paper, margin: m)
                let rot = p.bw > p.bh + 0.01          // tavola orizzontale: ruotata sul foglio verticale
                let pw = rot ? p.bh : p.bw, ph = rot ? p.bw : p.bh
                out.append(Sheet(across: sp.w, length: sp.h, copies: p.copies,
                             places: [Place(ref: p.ref, x: (sp.w - pw) / 2, y: (sp.h - ph) / 2, w: pw, h: ph, rot: rot)],
                             paper: sp.name))
            }
            return out
        }
        let roll = dnum(st["roll_width"], 914)
        let m = dnum(st["margin"], 5)
        let label = dbool(st["label"]) ? 8.0 : 0.0
        let mode = dstr(st["orient"], "verticale")

        if !dbool(st["nesting"]) {
            let b = dbool(st["oversize"]) ? m : 0
            var sheets: [Sheet] = []
            for p in pieces {
                let W = p.bw + 2 * b, H = p.bh + 2 * b
                if min(W, H) > roll {
                    throw LayoutError(message: "\(p.name) non entra nel rotolo da \(Int(roll)) mm")
                }
                let rot: Bool
                if mode == "pdf" {
                    rot = W > roll
                } else if mode == "verticale" {
                    rot = W > H
                } else if max(W, H) <= roll {
                    rot = H > W
                } else {
                    rot = W > roll
                }
                let pw = rot ? p.bh : p.bw, ph = rot ? p.bw : p.bh
                sheets.append(Sheet(across: pw + 2 * b, length: ph + 2 * b + label, copies: p.copies,
                                    places: [Place(ref: p.ref, x: b, y: b, w: pw, h: ph, rot: rot)]))
            }
            return sheets
        }

        let g = dnum(st["gap"], 6)
        let avail = roll - 2 * m
        let maxLen = max(300.0, dnum(st["max_len"], 2500) - 2 * m - label)
        var items: [Piece] = []
        for p in pieces {
            if min(p.bw, p.bh) > avail {
                throw LayoutError(message: "\(p.name) non entra nel rotolo da \(Int(roll)) mm")
            }
            for _ in 0..<max(1, p.copies) { items.append(p) }
        }
        items.sort { a, b in
            let ka = (max(a.bw, a.bh), min(a.bw, a.bh)), kb = (max(b.bw, b.bh), min(b.bw, b.bh))
            return ka.0 != kb.0 ? ka.0 > kb.0 : ka.1 > kb.1
        }

        final class Col { var x: Double; var w: Double; var used: Double
            init(_ x: Double, _ w: Double, _ u: Double) { self.x = x; self.w = w; used = u } }
        final class Shelf { var y: Double; var h: Double; var usedW: Double; var cols: [Col]
            init(_ y: Double, _ h: Double, _ u: Double, _ c: [Col]) { self.y = y; self.h = h; usedW = u; cols = c } }
        final class SheetB { var shelves: [Shelf] = []; var places: [Place] = [] }

        func orients(_ p: Piece) -> [(Double, Double, Bool)] {
            var o: [(Double, Double, Bool)] = [(p.bw, p.bh, false)]
            if abs(p.bw - p.bh) > 0.1 { o.append((p.bh, p.bw, true)) }
            if mode == "pdf" {
                o = p.bw <= avail + 0.01 ? o.filter { !$0.2 } : o.filter { $0.2 }
            }
            return o
        }

        var sheets: [SheetB] = []
        for p in items {
            var best: (Double, String, SheetB, Shelf, Col?, Double, Double, Bool)?
            for sh in sheets {
                for shelf in sh.shelves {
                    for (a, l, rot) in orients(p) {
                        for col in shelf.cols where a <= col.w + 0.01 && col.used + g + l <= shelf.h + 0.01 {
                            let waste = (col.w - a) * l
                            if best == nil || waste < best!.0 { best = (waste, "stack", sh, shelf, col, a, l, rot) }
                        }
                        if shelf.usedW + g + a <= avail + 0.01 && l <= shelf.h + 0.01 {
                            let waste = (shelf.h - l) * a
                            if best == nil || waste < best!.0 { best = (waste, "col", sh, shelf, nil, a, l, rot) }
                        }
                    }
                }
            }
            if let b = best {
                let (_, kind, sh, shelf, col, a, l, rot) = b
                var x = 0.0, y = 0.0
                if kind == "stack", let c = col {
                    x = c.x; y = shelf.y + c.used + g
                    c.used += g + l
                } else {
                    x = shelf.usedW + g; y = shelf.y
                    shelf.cols.append(Col(x, a, l))
                    shelf.usedW = x + a
                }
                sh.places.append(Place(ref: p.ref, x: m + x, y: m + y, w: a, h: l, rot: rot))
                continue
            }
            // nuovo ripiano
            let os = orients(p)
            let choice: (Double, Double, Bool)
            if mode == "risparmio" {
                choice = os.max { ($0.0 <= avail + 0.01 ? $0.0 : -1) < ($1.0 <= avail + 0.01 ? $1.0 : -1) }!
            } else {
                choice = os.min { ($0.0 <= avail + 0.01 ? $0.0 : 1e9) < ($1.0 <= avail + 0.01 ? $1.0 : 1e9) }!
            }
            let (a, l, rot) = choice
            var target: SheetB? = sheets.last
            var y = 0.0
            if let t = target, let last = t.shelves.last {
                y = last.y + last.h + g
                if y + l > maxLen { target = nil }
            }
            if target == nil {
                let nb = SheetB()
                sheets.append(nb)
                target = nb
                y = 0
            }
            target!.shelves.append(Shelf(y, l, a, [Col(0, a, l)]))
            target!.places.append(Place(ref: p.ref, x: m, y: m + y, w: a, h: l, rot: rot))
        }

        return sheets.map { sh in
            let usedW = sh.shelves.map { $0.usedW }.max() ?? 0
            let last = sh.shelves.last!
            let across = usedW + 2 * m
            var length = last.y + last.h + 2 * m + label
            if mode == "verticale" { length = max(length, across) }
            return Sheet(across: across, length: length, copies: 1, places: sh.places)
        }
    }
}

// MARK: - Composizione dei fogli in PDF

enum Composer {
    private static func t(_ a: CGAffineTransform, translate x: CGFloat, _ y: CGFloat) -> CGAffineTransform {
        return a.concatenating(CGAffineTransform(translationX: x, y: y))
    }

    private static func t(_ a: CGAffineTransform, rotate deg: CGFloat) -> CGAffineTransform {
        return a.concatenating(CGAffineTransform(rotationAngle: deg * .pi / 180))
    }

    private static func t(_ a: CGAffineTransform, scale sx: CGFloat, _ sy: CGFloat) -> CGAffineTransform {
        return a.concatenating(CGAffineTransform(scaleX: sx, y: sy))
    }

    /// Porta il contenuto della pagina in coordinate "come appare", origine 0,0.
    /// Disegna la pagina nello spazio della pagina. Usa PDFKit, che rispetta i livelli (OCG) nascosti
    /// come Anteprima; CGContext.drawPDFPage li disegna tutti (es. sfondi neri dei PDF di AutoCAD).
    static var useKit = true
    static func drawPage(_ ctx: CGContext, _ page: PDFPage, _ cg: CGPDFPage) {
        guard useKit else { ctx.drawPDFPage(cg); return }
        ctx.saveGState()
        ctx.concatenate(displayTransform(page).inverted())
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
    }

    static func displayTransform(_ page: PDFPage) -> CGAffineTransform {
        let cb = page.bounds(for: .cropBox)
        let w = cb.width, h = cb.height
        var tr = CGAffineTransform(translationX: -cb.minX, y: -cb.minY)
        switch ((page.rotation % 360) + 360) % 360 {
        case 90: tr = t(t(tr, rotate: -90), translate: 0, w)
        case 180: tr = t(t(tr, rotate: 180), translate: w, h)
        case 270: tr = t(t(tr, rotate: 90), translate: h, 0)
        default: break
        }
        return tr
    }

    /// Pagina -> spazio della porzione (origine in basso a sinistra della porzione, punti).
    static func preTransform(_ r: Ref, _ page: PDFPage) -> CGAffineTransform {
        var tr = displayTransform(page)
        if let c = r.crop {
            tr = t(tr, translate: -c.minX * MM, -(CGFloat(r.ph) - c.maxY) * MM)
        }
        return tr
    }

    /// Spazio della porzione -> foglio (specchio, rotazione, scala, posizione).
    static func postTransform(_ r: Ref, _ pl: Place, sheetHeight H: CGFloat) -> CGAffineTransform {
        var tr = CGAffineTransform.identity
        let w0 = CGFloat(r.w) * MM, h0 = CGFloat(r.h) * MM
        if r.mh { tr = t(t(tr, scale: -1, 1), translate: w0, 0) }
        if r.mv { tr = t(t(tr, scale: 1, -1), translate: 0, h0) }
        switch r.urot % 360 {
        case 90: tr = t(t(tr, rotate: -90), translate: 0, w0)
        case 180: tr = t(t(tr, rotate: 180), translate: w0, h0)
        case 270: tr = t(t(tr, rotate: 90), translate: h0, 0)
        default: break
        }
        tr = t(tr, scale: CGFloat(r.s), CGFloat(r.s))
        tr = t(tr, translate: CGFloat(r.ox) * MM, CGFloat(r.oy) * MM)
        if pl.rot { tr = t(t(tr, rotate: 90), translate: CGFloat(r.bh) * MM, 0) }
        let X = CGFloat(pl.x) * MM
        let Y = H - CGFloat(pl.y + pl.h) * MM
        return t(tr, translate: X, Y)
    }

    static func placeTransform(_ r: Ref, _ pl: Place, sheetHeight H: CGFloat) -> CGAffineTransform? {
        guard let page = r.file.doc.page(at: r.page) else { return nil }
        return preTransform(r, page).concatenating(postTransform(r, pl, sheetHeight: H))
    }

    /// Disegna la tavola (porzione, dettagli a lente) nello spazio già trasformato della porzione.
    static func drawContent(_ ctx: CGContext, _ r: Ref, _ page: PDFPage, _ cg: CGPDFPage) {
        let W1 = CGFloat(r.w) * MM, H1 = CGFloat(r.h) * MM
        let pre = preTransform(r, page)
        ctx.clip(to: CGRect(x: 0, y: 0, width: W1, height: H1))
        let mx = CGFloat(r.crop?.minX ?? 0), my = CGFloat(r.crop?.minY ?? 0)
        func markPath(_ ms: [Mark]) -> CGPath {
            let p = CGMutablePath()
            for m in ms {
                let pts = m.pts.map { CGPoint(x: ($0.x - mx) * MM, y: H1 - ($0.y - my) * MM) }
                guard let f = pts.first else { continue }
                if m.rect, pts.count >= 2 {
                    p.addRect(CGRect(x: min(f.x, pts[1].x), y: min(f.y, pts[1].y), width: abs(pts[1].x - f.x), height: abs(pts[1].y - f.y)))
                    continue
                }
                let one = CGMutablePath()
                one.move(to: f)
                if pts.count == 1 { one.addLine(to: CGPoint(x: f.x + 0.01, y: f.y)) }
                for q in pts.dropFirst() { one.addLine(to: q) }
                p.addPath(one.copy(strokingWithWidth: CGFloat(m.width) * MM, lineCap: .round, lineJoin: .round, miterLimit: 10))
            }
            return p
        }
        let keep = r.marks.filter { $0.keep }, drop = r.marks.filter { !$0.keep }
        ctx.saveGState()                                         // la maschera vale per il disegno, non per nuvole e crocini
        if !keep.isEmpty { ctx.addPath(markPath(keep)); ctx.clip(using: .winding) }   // stampa solo le zone evidenziate
        ctx.saveGState()
        ctx.concatenate(pre)
        ctx.clip(to: page.bounds(for: .cropBox))
        if !r.zones.isEmpty, let img = Adjust.image(page, cg, adj: [0, 1, 0], maxPx: 9000, dpi: 300) {
            ctx.interpolationQuality = .high
            ctx.draw(img, in: page.bounds(for: .cropBox))      // tutto in grigio…
        } else if !r.adj.isEmpty || r.raster, let img = Adjust.image(page, cg, adj: r.adj.isEmpty ? [] : r.adj, maxPx: 9000, dpi: r.raster ? 300 : 200) {
            ctx.interpolationQuality = .high
            ctx.draw(img, in: page.bounds(for: .cropBox))
        } else {
            Composer.drawPage(ctx, page, cg)
        }
        ctx.restoreGState()
        let ox = CGFloat(r.crop?.minX ?? 0), oy = CGFloat(r.crop?.minY ?? 0)
        func box(_ z: CGRect) -> CGRect { CGRect(x: (z.minX - ox) * MM, y: H1 - (z.maxY - oy) * MM, width: z.width * MM, height: z.height * MM) }
        for z in r.zones {                                     // …e le zone scelte a colori, vettoriali
            ctx.saveGState()
            ctx.clip(to: box(z))
            ctx.concatenate(pre)
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(page.bounds(for: .cropBox))
            Composer.drawPage(ctx, page, cg)
            ctx.restoreGState()
        }
        if !drop.isEmpty {                                    // zone «non stampare»: coperte di bianco
            ctx.saveGState(); ctx.setFillColor(NSColor.white.cgColor)
            ctx.addPath(markPath(drop)); ctx.fillPath(using: .winding); ctx.restoreGState()
        }
        ctx.restoreGState()
        for c in r.clouds { drawCloud(ctx, box(c.r), c.rev) }
        if let g = r.reg { drawRegistration(ctx, box(g), r) }
        for d in r.details {
            let C = CGPoint(x: (CGFloat(d.cx) - ox) * MM, y: H1 - (CGFloat(d.cy) - oy) * MM)
            let T = CGPoint(x: (CGFloat(d.tx) - ox) * MM, y: H1 - (CGFloat(d.ty) - oy) * MM)
            let R = CGFloat(d.r) * MM, RT = R * CGFloat(d.k)
            // linea di richiamo tra i due cerchi
            let dx = T.x - C.x, dy = T.y - C.y, L = max(1, hypot(dx, dy))
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(0.7)
            ctx.move(to: CGPoint(x: C.x + dx / L * R, y: C.y + dy / L * R))
            ctx.addLine(to: CGPoint(x: T.x - dx / L * RT, y: T.y - dy / L * RT))
            ctx.strokePath()
            ctx.strokeEllipse(in: CGRect(x: C.x - R, y: C.y - R, width: 2 * R, height: 2 * R))
            ctx.restoreGState()
            // ingrandimento
            ctx.saveGState()
            let disk = CGRect(x: T.x - RT, y: T.y - RT, width: 2 * RT, height: 2 * RT)
            ctx.addEllipse(in: disk); ctx.clip()
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(disk)
            ctx.translateBy(x: T.x, y: T.y)
            ctx.scaleBy(x: CGFloat(d.k), y: CGFloat(d.k))
            ctx.translateBy(x: -C.x, y: -C.y)
            ctx.concatenate(pre)
            ctx.clip(to: page.bounds(for: .cropBox))
            Composer.drawPage(ctx, page, cg)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: disk)
            ctx.restoreGState()
            var lab = String(format: "DETTAGLIO ×%.0f", d.k)
            if d.k != d.k.rounded() { lab = String(format: "DETTAGLIO ×%.1f", d.k) }
            if r.scale.hasPrefix("arch:") || r.scale.hasPrefix("cal:") {
                let p = r.scale.split(separator: ":")
                if p.count == 3, let n = Double(p[r.scale.hasPrefix("arch:") ? 2 : 1]) {
                    lab += String(format: " — SCALA 1:%.0f", n / d.k)
                }
            }
            let fs = max(10, min(28, RT / 6))
            let tw = textWidth(lab, size: fs, bold: true)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: T.x - tw / 2 - 2, y: T.y - RT - fs * 1.6, width: tw + 4, height: fs * 1.3))
            drawText(ctx, lab, at: CGPoint(x: T.x - tw / 2, y: T.y - RT - fs * 1.5), size: fs, bold: true)
        }
    }

    /// Linee di piega per ridurre una tavola W×H (mm) in A4 con il cartiglio in basso a destra davanti.
    /// Verticali: 210 dal bordo destro, poi a fisarmonica ogni 190 (fino a lasciare la banda di rilegatura);
    /// orizzontali: 297 dal basso, poi ogni 297.
    static func foldLines(_ W: Double, _ H: Double) -> (v: [Double], h: [Double]) {
        var v: [Double] = [], h: [Double] = []
        if W > 215 {
            var x = W - 210
            v.append(x)
            while x - 190 > 20 + 5 { x -= 190; v.append(x) }
        }
        if H > 302 {
            var y = H - 297
            h.append(y)
            while y - 297 > 5 { y -= 297; h.append(y) }
        }
        return (v, h)
    }

    /// Segni di piega nei margini della tavola (piccoli trattini fuori dal disegno, dove c'è spazio).
    static func drawFoldMarks(_ ctx: CGContext, _ r: Ref, _ pl: Place, sheetHeight H: CGFloat) {
        let f = foldLines(r.bw, r.bh)
        guard !f.v.isEmpty || !f.h.isEmpty else { return }
        var bt = CGAffineTransform.identity
        if pl.rot { bt = t(t(bt, rotate: 90), translate: CGFloat(r.bh) * MM, 0) }
        bt = t(bt, translate: CGFloat(pl.x) * MM, H - CGFloat(pl.y + pl.h) * MM)
        let W = CGFloat(r.bw) * MM, Hh = CGFloat(r.bh) * MM, L: CGFloat = 4 * MM
        ctx.saveGState()
        ctx.concatenate(bt)
        ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(0.5)
        for x in f.v {
            let X = CGFloat(x) * MM
            ctx.move(to: CGPoint(x: X, y: Hh)); ctx.addLine(to: CGPoint(x: X, y: Hh - L))
            ctx.move(to: CGPoint(x: X, y: 0)); ctx.addLine(to: CGPoint(x: X, y: L))
        }
        for y in f.h {
            let Y = Hh - CGFloat(y) * MM
            ctx.move(to: CGPoint(x: 0, y: Y)); ctx.addLine(to: CGPoint(x: L, y: Y))
            ctx.move(to: CGPoint(x: W, y: Y)); ctx.addLine(to: CGPoint(x: W - L, y: Y))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawText(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, bold: Bool = false,
                         color: NSColor = .black) {
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let font = NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
        NSGraphicsContext.restoreGraphicsState()
    }

    static func textWidth(_ s: String, size: CGFloat, bold: Bool = false) -> CGFloat {
        let font = NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
        return (s as NSString).size(withAttributes: [.font: font]).width
    }

    /// Piastrellatura: linee tratteggiate dove inizia la sovrapposizione e nome della tessera.
    static func drawTileMarks(_ ctx: CGContext, _ c: CGRect, _ pl: Place, _ H: CGFloat, _ r: Ref, ov: Double) {
        let x0 = c.minX * MM, x1 = c.maxX * MM, yTop = H - c.minY * MM, yBot = H - c.maxY * MM
        let o = CGFloat(ov) * MM
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedWhite: 0, alpha: 0.55).cgColor)
        ctx.setLineWidth(0.4)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        if pl.tileEdges.contains("r") { ctx.move(to: CGPoint(x: x1 - o, y: yBot)); ctx.addLine(to: CGPoint(x: x1 - o, y: yTop)) }
        if pl.tileEdges.contains("b") { ctx.move(to: CGPoint(x: x0, y: yBot + o)); ctx.addLine(to: CGPoint(x: x1, y: yBot + o)) }
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(0.6)
        ctx.stroke(CGRect(x: x0, y: yBot, width: x1 - x0, height: yTop - yBot))
        ctx.restoreGState()
        let txt = "\(r.file.name) p.\(r.page + 1) — \(pl.tile)"
        let tw = textWidth(txt, size: 6.5)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: x0 + 3, y: yTop - 11, width: tw + 6, height: 9))
        drawText(ctx, txt, at: CGPoint(x: x0 + 6, y: yTop - 10), size: 6.5)
    }

    /// Testo della scala per il timbro.
    static func scaleText(_ r: Ref) -> String {
        if r.scale.hasPrefix("arch:") {
            let p = r.scale.split(separator: ":")
            if p.count == 3 { return "SCALA 1:\(p[2])  (disegno 1:\(p[1]))" }
        }
        if r.scale.hasPrefix("cal:") {
            let p = r.scale.split(separator: ":")
            if p.count == 3 { return "SCALA 1:\(p[1]) (calibrata)" }
        }
        if abs(r.s - 1) < 0.001 { return "STAMPA AL 100%" }
        return String(format: "RIDOTTA AL %.0f%% — NON IN SCALA", r.s * 100)
    }

    /// Nuvola di revisione attorno a b, con triangolo e lettera nell'angolo in alto a destra.
    static func drawCloud(_ ctx: CGContext, _ b: CGRect, _ rev: String) {
        let red = NSColor(calibratedRed: 0.78, green: 0.12, blue: 0.1, alpha: 1).cgColor
        ctx.saveGState()
        ctx.setStrokeColor(red); ctx.setLineWidth(0.5); ctx.setLineCap(.round)
        let arc: CGFloat = max(3 * MM, min(9 * MM, min(b.width, b.height) / 6))
        // giro del rettangolo in senso orario con archi verso l'esterno
        let corners = [CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.minY)]
        let path = CGMutablePath()
        path.move(to: corners[0])
        for k in 0..<4 {
            let a = corners[k], c = corners[(k + 1) % 4]
            let len = hypot(c.x - a.x, c.y - a.y)
            let n = max(1, Int((len / arc).rounded()))
            let dx = (c.x - a.x) / CGFloat(n), dy = (c.y - a.y) / CGFloat(n)
            // normale verso l'esterno (giro orario in coordinate con y verso l'alto)
            let nx = dy / max(0.001, hypot(dx, dy)), ny = -dx / max(0.001, hypot(dx, dy))
            for i in 0..<n {
                let p0 = CGPoint(x: a.x + dx * CGFloat(i), y: a.y + dy * CGFloat(i))
                let p1 = CGPoint(x: p0.x + dx, y: p0.y + dy)
                let mid = CGPoint(x: (p0.x + p1.x) / 2 + nx * arc * 0.55, y: (p0.y + p1.y) / 2 + ny * arc * 0.55)
                path.addQuadCurve(to: p1, control: mid)
            }
        }
        ctx.addPath(path); ctx.strokePath()
        // triangolo con la revisione
        let t: CGFloat = 7 * MM, cx = b.maxX + arc * 0.4, cy = b.maxY + arc * 0.4
        ctx.move(to: CGPoint(x: cx - t / 2, y: cy)); ctx.addLine(to: CGPoint(x: cx + t / 2, y: cy)); ctx.addLine(to: CGPoint(x: cx, y: cy + t * 0.87)); ctx.closePath()
        ctx.setFillColor(NSColor.white.cgColor); ctx.drawPath(using: .fillStroke)
        let s = rev.isEmpty ? "A" : String(rev.prefix(2)).uppercased()
        let w = textWidth(s, size: 9, bold: true)
        drawText(ctx, s, at: CGPoint(x: cx - w / 2, y: cy + 1.2 * MM), size: 9, bold: true, color: NSColor(cgColor: red) ?? .red)
        ctx.restoreGState()
    }

    /// Stampa sostitutiva: linea di taglio sulla zona da sostituire e crocini di registro sugli angoli.
    static func drawRegistration(_ ctx: CGContext, _ b: CGRect, _ r: Ref) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedRed: 0.85, green: 0.2, blue: 0.1, alpha: 1).cgColor)
        ctx.setLineWidth(0.35)
        ctx.setLineDash(phase: 0, lengths: [4, 2.5])
        ctx.stroke(b)
        ctx.setLineDash(phase: 0, lengths: [])
        let L: CGFloat = 4 * MM, R: CGFloat = 1.6 * MM
        for p in [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)] {
            ctx.move(to: CGPoint(x: p.x - L, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + L, y: p.y))
            ctx.move(to: CGPoint(x: p.x, y: p.y - L)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + L))
            ctx.addEllipse(in: CGRect(x: p.x - R, y: p.y - R, width: 2 * R, height: 2 * R))
        }
        ctx.strokePath()
        if let g = r.reg {
            let t = String(format: "SOSTITUTIVA — zona x %.0f–%.0f, y %.0f–%.0f mm della tavola · taglia sul tratteggio oppure sovrapponi facendo coincidere i crocini",
                           g.minX, g.maxX, g.minY, g.maxY)
            drawText(ctx, t, at: CGPoint(x: b.minX, y: b.maxY + 1.5 * MM), size: 6, color: NSColor(calibratedRed: 0.85, green: 0.2, blue: 0.1, alpha: 1))
        }
        ctx.restoreGState()
    }

    /// Striscia di controllo della scala in fondo al foglio: barra di 100 mm e barre di scala delle tavole.
    static func drawScaleGuard(_ ctx: CGContext, x0: CGFloat, y0: CGFloat, items: [(String, Double)]) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.cgColor); ctx.setFillColor(NSColor.black.cgColor)
        ctx.setLineWidth(0.25)
        let L = 100 * MM, h: CGFloat = 2.5 * MM
        ctx.stroke(CGRect(x: x0, y: y0, width: L, height: h))
        for i in 0...100 {
            let x = x0 + CGFloat(i) * MM
            let t: CGFloat = i % 10 == 0 ? h : (i % 5 == 0 ? h * 0.65 : h * 0.4)
            ctx.move(to: CGPoint(x: x, y: y0)); ctx.addLine(to: CGPoint(x: x, y: y0 + t))
        }
        ctx.strokePath()
        for i in stride(from: 0, to: 100, by: 20) { ctx.fill(CGRect(x: x0 + CGFloat(i) * MM, y: y0 - 1 * MM, width: 10 * MM, height: 1 * MM)) }
        let cap = "CONTROLLO SCALA — questa barra deve misurare 100 mm (±0,5): se no, la stampa è stata ridimensionata"
        drawText(ctx, cap, at: CGPoint(x: x0, y: y0 + h + 1.2 * MM), size: 6)
        var x = x0 + max(L, textWidth(cap, size: 6)) + 8 * MM
        for (name, n) in items where n > 0 {
            // barra di scala: 1, 5, 10 o 50 m a seconda della scala
            let metres: Double = n <= 25 ? 1 : (n <= 100 ? 5 : (n <= 500 ? 10 : 50))
            let len = CGFloat(metres * 1000 / n) * MM
            ctx.stroke(CGRect(x: x, y: y0, width: len, height: 1.2 * MM))
            for k in 0..<5 where k % 2 == 0 { ctx.fill(CGRect(x: x + len * CGFloat(k) / 5, y: y0, width: len / 5, height: 1.2 * MM)) }
            drawText(ctx, "\(name) · 1:\(Int(n.rounded())) · \(Int(metres)) m", at: CGPoint(x: x, y: y0 + h + 1.2 * MM), size: 6)
            x += max(len, textWidth("\(name) · 1:\(Int(n.rounded())) · \(Int(metres)) m", size: 6)) + 8 * MM
        }
        ctx.restoreGState()
    }

    /// Tagli a ghigliottina: scompone il foglio con tagli dritti da bordo a bordo e li numera nell'ordine.
    static func guillotineCuts(_ places: [Place], W: Double, H: Double, gap: Double) -> (cuts: [(CGPoint, CGPoint)], ok: Bool) {
        var cuts: [(CGPoint, CGPoint)] = []
        var ok = true
        func split(_ ps: [Place], _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
            if ps.count <= 1 { return }
            // tagli orizzontali possibili: y tra due tavole che nessuna attraversa
            let ys = Set(ps.map { $0.y + $0.h }).sorted()
            for y in ys where y < y1 - 0.5 {
                let above = ps.filter { $0.y + $0.h <= y + 0.01 }, below = ps.filter { $0.y >= y - 0.01 }
                if !above.isEmpty && above.count + below.count == ps.count && !below.isEmpty {
                    let cy = (y + (below.map { $0.y }.min() ?? y)) / 2
                    cuts.append((CGPoint(x: x0, y: cy), CGPoint(x: x1, y: cy)))
                    split(above, x0, y0, x1, cy); split(below, x0, cy, x1, y1)
                    return
                }
            }
            let xs = Set(ps.map { $0.x + $0.w }).sorted()
            for x in xs where x < x1 - 0.5 {
                let left = ps.filter { $0.x + $0.w <= x + 0.01 }, right = ps.filter { $0.x >= x - 0.01 }
                if !left.isEmpty && left.count + right.count == ps.count && !right.isEmpty {
                    let cx = (x + (right.map { $0.x }.min() ?? x)) / 2
                    cuts.append((CGPoint(x: cx, y: y0), CGPoint(x: cx, y: y1)))
                    split(left, x0, y0, cx, y1); split(right, cx, y0, x1, y1)
                    return
                }
            }
            ok = false
        }
        split(places, 0, 0, W, H)
        return (cuts, ok)
    }

    /// Timbro facoltativo sulla tavola: testo, data, scala. Disegnato nel verso di lettura della tavola.
    static func drawStamp(_ ctx: CGContext, _ r: Ref, _ pl: Place, sheetHeight H: CGFloat, _ st: [String: Any], date: String) {
        var lines: [String] = []
        var txt = dstr(st["stamp_text"]).trimmingCharacters(in: .whitespaces)
        if txt == "custom" { txt = dstr(st["stamp_custom"]).trimmingCharacters(in: .whitespaces) }
        if !txt.isEmpty { lines.append(txt.uppercased()) }
        let rev = dstr(st["stamp_rev"]).trimmingCharacters(in: .whitespaces)
        if !rev.isEmpty { lines.append(rev.uppercased().hasPrefix("REV") ? rev.uppercased() : "REV. " + rev.uppercased()) }
        if dbool(st["stamp_num"]) && !r.number.isEmpty { lines.append(r.number) }
        if dbool(st["stamp_date"]) { lines.append(date) }
        if dbool(st["stamp_scale"]) { lines.append(scaleText(r)) }
        let logo: CGImage? = dbool(st["stamp_logo"]) ? ImageSheet.logoImage(dstr(st["logo"], "Logo-signorotto")) : nil
        guard !lines.isEmpty || logo != nil else { return }
        var bt = CGAffineTransform.identity
        if pl.rot { bt = t(t(bt, rotate: 90), translate: CGFloat(r.bh) * MM, 0) }
        bt = t(bt, translate: CGFloat(pl.x) * MM, H - CGFloat(pl.y + pl.h) * MM)
        let W = CGFloat(r.bw) * MM, Hh = CGFloat(r.bh) * MM
        ctx.saveGState()
        ctx.concatenate(bt)
        let pos = dstr(st["stamp_pos"], "tl")
        if pos == "diag" && !txt.isEmpty {
            let size = max(18, min(W, Hh) * 0.11)
            let tw = textWidth(lines[0], size: size, bold: true)
            ctx.saveGState()
            ctx.translateBy(x: W / 2, y: Hh / 2)
            ctx.rotate(by: atan2(Hh, W))
            drawText(ctx, lines[0], at: CGPoint(x: -tw / 2, y: -size * 0.35), size: size, bold: true,
                     color: NSColor(calibratedWhite: 0, alpha: 0.18))
            ctx.restoreGState()
            lines.removeFirst()
        }
        if !lines.isEmpty || logo != nil {
            let fs: CGFloat = max(7, min(11, min(W, Hh) / 60))
            let pad: CGFloat = 4, lh = fs * 1.35
            let logoH: CGFloat = logo != nil ? fs * 1.5 : 0
            let logoW: CGFloat = logo.map { logoH * CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? 0
            let bw = max(lines.map { textWidth($0, size: fs, bold: true) }.max() ?? 0, logoW) + pad * 2
            let bh = CGFloat(lines.count) * lh + pad * 2 - (lines.isEmpty ? 0 : (lh - fs * 1.1)) + (logo != nil ? logoH + (lines.isEmpty ? 0 : pad) : 0)
            let inset = 8 * MM
            let x = (pos == "tr" || pos == "br") ? W - inset - bw : inset
            let y = (pos == "bl" || pos == "br") ? inset : Hh - inset - bh
            let box = CGRect(x: x, y: y, width: bw, height: bh)
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(box)
            ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(0.8); ctx.stroke(box)
            var top = y + bh - pad
            if let l = logo {
                ctx.draw(l, in: CGRect(x: x + pad, y: top - logoH, width: logoW, height: logoH))
                top -= logoH + pad
            }
            for (i, l) in lines.enumerated() {
                drawText(ctx, l, at: CGPoint(x: x + pad, y: top - fs * 1.05 - CGFloat(i) * lh), size: fs, bold: i == 0)
            }
        }
        ctx.restoreGState()
    }

    static func build(_ sheets: [Sheet], refs: [String: Ref], st: [String: Any], to url: URL, label: String) throws {
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw LayoutError(message: "impossibile creare il PDF")
        }
        let g = dnum(st["gap"], 6)
        let m = dnum(st["margin"], 5)
        let df = DateFormatter(); df.dateFormat = "dd/MM/yyyy HH:mm"
        let stampDate = "STAMPATA IL " + df.string(from: Date())
        for sh in sheets {
            let guard_ = dbool(st["scaleguard"])
            let roll = dstr(st["ptype"]) != "fogli" && sh.paper.isEmpty
            let W = CGFloat(sh.across) * MM, H = CGFloat(sh.length) * MM
            var mb = CGRect(x: 0, y: 0, width: W, height: H)
            let info = [kCGPDFContextMediaBox as String: NSData(bytes: &mb, length: MemoryLayout<CGRect>.size)]
            ctx.beginPDFPage(info as CFDictionary)
            var names: [String] = []
            for pl in sh.places {
                guard let r = refs[pl.ref], let page = r.file.doc.page(at: r.page), let cg = page.pageRef else { continue }
                ctx.saveGState()
                if let c = pl.clip {
                    ctx.clip(to: CGRect(x: c.minX * MM, y: H - c.maxY * MM, width: c.width * MM, height: c.height * MM))
                }
                ctx.concatenate(postTransform(r, pl, sheetHeight: H))
                drawContent(ctx, r, page, cg)
                ctx.restoreGState()
                if (r.fold || dbool(st["foldmarks"])) && pl.tile.isEmpty { drawFoldMarks(ctx, r, pl, sheetHeight: H) }
                if let c = pl.clip, !pl.tile.isEmpty {
                    drawTileMarks(ctx, c, pl, H, r, ov: dnum(st["overlap"], 10))
                    names.append("\(r.file.name) p.\(r.page + 1) \(pl.tile)")
                    continue
                }
                if dbool(st["stamp"]) { drawStamp(ctx, r, pl, sheetHeight: H, st, date: stampDate) }
                names.append("\(r.file.name) p.\(r.page + 1)")
                if dbool(st["cutmarks"]) {
                    let L = CGFloat(min(4.0, dbool(st["nesting"]) ? g / 2 - 0.5 : 4.0)) * MM
                    if L > 0.8 * MM {
                        let X = CGFloat(pl.x) * MM, Y = H - CGFloat(pl.y + pl.h) * MM
                        let x1 = X + CGFloat(pl.w) * MM, y1 = Y + CGFloat(pl.h) * MM
                        ctx.saveGState()
                        ctx.setStrokeColor(NSColor.black.cgColor)
                        ctx.setLineWidth(0.3)
                        for (cx, dx) in [(X, CGFloat(-1)), (x1, CGFloat(1))] {
                            for (cy, dy) in [(Y, CGFloat(-1)), (y1, CGFloat(1))] {
                                ctx.move(to: CGPoint(x: cx + dx * 0.5, y: cy)); ctx.addLine(to: CGPoint(x: cx + dx * L, y: cy))
                                ctx.move(to: CGPoint(x: cx, y: cy + dy * 0.5)); ctx.addLine(to: CGPoint(x: cx, y: cy + dy * L))
                            }
                        }
                        ctx.strokePath()
                        ctx.restoreGState()
                    }
                }
            }
            if dbool(st["guillotine"]) && sh.places.count > 1 && sh.places.allSatisfy({ $0.tile.isEmpty }) {
                let (cuts, ok) = guillotineCuts(sh.places, W: sh.across, H: sh.length, gap: g)
                ctx.saveGState()
                ctx.setStrokeColor(NSColor(calibratedWhite: 0.45, alpha: 1).cgColor)
                ctx.setLineWidth(0.25); ctx.setLineDash(phase: 0, lengths: [3, 2])
                for (n, c) in cuts.enumerated() {
                    let a = CGPoint(x: c.0.x * MM, y: H - c.0.y * MM), b = CGPoint(x: c.1.x * MM, y: H - c.1.y * MM)
                    ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
                    let t = "✂\(n + 1)"
                    let horizontal = abs(a.y - b.y) < 0.1
                    drawText(ctx, t, at: horizontal ? CGPoint(x: a.x + 1.5 * MM, y: a.y + 0.6 * MM) : CGPoint(x: a.x + 0.8 * MM, y: a.y - 3.5 * MM), size: 6.5, bold: true,
                             color: NSColor(calibratedWhite: 0.3, alpha: 1))
                }
                ctx.restoreGState()
                if !ok { drawText(ctx, "Disposizione non tagliabile solo con tagli dritti: usa «Disponi a mano»", at: CGPoint(x: CGFloat(m) * MM, y: H - CGFloat(m) * MM + 1), size: 6) }
            }
            if guard_ {
                let items: [(String, Double)] = sh.places.compactMap { pl in
                    guard let r = refs[pl.ref], pl.tile.isEmpty else { return nil }
                    return ("p.\(r.page + 1)", r.printScale)
                }
                var seen = Set<String>()
                let uniq = items.filter { seen.insert("\($0.1)").inserted }
                drawScaleGuard(ctx, x0: CGFloat(m + 2) * MM, y0: roll ? CGFloat(4) * MM : CGFloat(m + 1) * MM, items: uniq)
            }
            if dbool(st["label"]) {
                var txt = label + "   " + names.joined(separator: ", ")
                if txt.count > 220 { txt = String(txt.prefix(217)) + "..." }
                drawText(ctx, txt, at: CGPoint(x: CGFloat(m) * MM + 2, y: CGFloat(m + 2.5) * MM), size: 7)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// Foglio di prova orientamento: freccia verso il bordo che esce per primo.
    static func testSheet(to url: URL, across: Double = 420, length: Double = 297, margin: Double = 5) throws {
        let W = CGFloat(across) * MM, H = CGFloat(length) * MM
        var box = CGRect(x: 0, y: 0, width: W, height: H)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw LayoutError(message: "impossibile creare il PDF")
        }
        ctx.beginPDFPage(nil)
        let m = CGFloat(margin + 3) * MM, cx = W / 2
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.setLineWidth(2)
        ctx.stroke(CGRect(x: m, y: m, width: W - 2 * m, height: H - 2 * m))
        ctx.move(to: CGPoint(x: cx, y: H * 0.30)); ctx.addLine(to: CGPoint(x: cx, y: H * 0.80)); ctx.strokePath()
        ctx.move(to: CGPoint(x: cx, y: H - m - 8))
        ctx.addLine(to: CGPoint(x: cx - 40, y: H * 0.76))
        ctx.addLine(to: CGPoint(x: cx + 40, y: H * 0.76))
        ctx.closePath(); ctx.fillPath()
        drawText(ctx, "QUESTO BORDO DEVE USCIRE PER PRIMO", at: CGPoint(x: m + 20, y: H * 0.86), size: 22, bold: true)
        drawText(ctx, "Foglio di prova Print+ - \(Int(across)) x \(Int(length)) mm (largo \(Int(across)) mm sul rotolo)",
                 at: CGPoint(x: m + 20, y: H * 0.20), size: 14)
        drawText(ctx, "Se la freccia punta verso il plotter e la scritta si legge dritta, l'orientamento è corretto.",
                 at: CGPoint(x: m + 20, y: H * 0.13), size: 12)
        drawText(ctx, "<- LARGHEZZA DEL ROTOLO ->", at: CGPoint(x: m + 20, y: m + 12), size: 12)
        ctx.endPDFPage()
        ctx.closePDF()
    }
}

// MARK: - Miniature

enum Thumbs {
    /// La pagina contiene colori? (miniatura: pixel con differenza tra i canali sopra soglia)
    static func isColor(_ f: LoadedPDF, page: Int) -> Bool {
        guard let p = f.doc.page(at: page) else { return true }
        let b = p.bounds(for: .cropBox)
        let k: CGFloat = 400 / max(b.width, b.height)
        let img = p.thumbnail(of: NSSize(width: max(1, b.width * k), height: max(1, b.height * k)), for: .cropBox)
        var rect = NSRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return true }
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return true }
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var colored = 0
        var i = 0
        while i < buf.count {
            let r = Int(buf[i]), g = Int(buf[i + 1]), bl = Int(buf[i + 2])
            if max(r, max(g, bl)) - min(r, min(g, bl)) > 40 { colored += 1 }
            i += 4
        }
        return colored > max(20, w * h / 2000)   // più dello 0,05% dei pixel
    }

    static func png(_ f: LoadedPDF, page: Int, size: CGFloat = 360) -> Data? {
        guard let p = f.doc.page(at: page) else { return nil }
        let b = p.bounds(for: .cropBox)
        var w = b.width, h = b.height
        if ((p.rotation % 360) + 360) % 180 == 90 { swap(&w, &h) }
        let k = size / max(w, h)
        let img = p.thumbnail(of: NSSize(width: max(1, w * k), height: max(1, h * k)), for: .cropBox)
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
