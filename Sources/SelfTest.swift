import Cocoa
import Quartz

/// `PrintPlus --selftest <cartella>`: verifica del motore senza interfaccia (usata dalla compilazione su GitHub).
enum SelfTest {
    static func makeSource(_ url: URL) {
        let sizes: [(Double, Double)] = [(841, 594), (420, 594), (297, 420), (297, 420), (1189, 841)]
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        for (i, s) in sizes.enumerated() {
            var mb = CGRect(x: 0, y: 0, width: CGFloat(s.0) * MM, height: CGFloat(s.1) * MM)
            let info = [kCGPDFContextMediaBox as String: NSData(bytes: &mb, length: MemoryLayout<CGRect>.size)]
            ctx.beginPDFPage(info as CFDictionary)
            ctx.setLineWidth(6)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.stroke(mb.insetBy(dx: 4, dy: 4))
            ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: mb.width, y: mb.height)); ctx.strokePath()
            ctx.setFillColor(NSColor(calibratedRed: 0, green: 0.63, blue: 0.89, alpha: 1).cgColor)
            if i != 2 { ctx.fill(CGRect(x: 40, y: mb.height - 160, width: 120, height: 120)) }   // quadrato ciano (tavola 3 in bianco e nero)
            Composer.drawText(ctx, "TAVOLA \(i + 1)  \(Int(s.0))x\(Int(s.1))", at: CGPoint(x: 180, y: mb.height - 120), size: 70, bold: true)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        // pagina 4 con rotazione /Rotate 90 (come molti PDF da AutoCAD)
        if let d = PDFDocument(url: url), let p = d.page(at: 3) {
            p.rotation = 90
            d.write(to: url)
        }
    }

    static func render(_ pdf: URL, prefix: URL) {
        guard let d = PDFDocument(url: pdf) else { print("ERRORE: PDF non leggibile \(pdf.path)"); return }
        for i in 0..<d.pageCount {
            guard let p = d.page(at: i) else { continue }
            let b = p.bounds(for: .mediaBox)
            let k: CGFloat = 900 / max(b.width, b.height)
            let img = p.thumbnail(of: NSSize(width: b.width * k, height: b.height * k), for: .mediaBox)
            if let t = img.tiffRepresentation, let r = NSBitmapImageRep(data: t),
               let png = r.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: prefix.path + "_\(i + 1).png"))
            }
        }
    }

    static func run(_ dir: String) -> Int32 {
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let src = out.appendingPathComponent("sorgente.pdf")
        makeSource(src)
        let api = Api.shared
        let r = api.addFile(src)
        guard let id = r["id"] as? String else { print("ERRORE caricamento: \(r)"); return 1 }
        var fails = 0
        print("Pagine lette:", r["pages"] ?? "")
        print("Controllo PDF:", r["checks"] ?? "")
        if let f = api.files[id] {
            let cols: [Bool] = api.pdfQueue.sync { (0..<f.pages.count).map { api.pageIsColor(f, $0) } }
            print("Colore per pagina:", cols, cols == [true, true, false, true, true] ? "OK" : "ERRATO")
            if cols != [true, true, false, true, true] { fails += 1 }
        }
        render(src, prefix: out.appendingPathComponent("00_sorgente"))

        func items(_ extra: [Int: [String: Any]] = [:]) -> [[String: Any]] {
            return (1...5).map { n in
                var it: [String: Any] = ["file": id, "page": n, "copies": 1, "scale": "100", "rot": 0, "mh": false, "mv": false]
                for (k, v) in extra[n] ?? [:] { it[k] = v }
                return it
            }
        }
        let cases: [(String, [String: Any], [[String: Any]])] = [
            ("01_affianca_verticale", ["nesting": true, "orient": "verticale", "label": true], items()),
            ("02_affianca_risparmio", ["nesting": true, "orient": "risparmio"], items()),
            ("03_singoli_comePDF", ["nesting": false, "orient": "pdf"], items()),
            ("08_fogli_auto", ["ptype": "fogli", "paper": "auto", "label": false], items([2: ["rot": 90]])),
            ("09_fogli_4perA4_timbro", ["ptype": "fogli", "paper": "A4", "nup": 4, "stamp": true, "stamp_text": "Bozza",
                                        "stamp_pos": "tr", "stamp_date": true, "stamp_scale": true], items()),
            ("10_rotolo_timbro_diag_scala", ["nesting": true, "orient": "verticale", "stamp": true, "stamp_text": "Per approvazione",
                                             "stamp_pos": "diag", "stamp_date": true, "stamp_scale": true],
             items([1: ["scale": "arch:100:200"], 5: ["scale": "fit:A2"]])),
            ("11_fogli_piastrella_A3", ["ptype": "fogli", "paper": "A3", "tile": true, "overlap": 10], items()),
            ("12_rotolo_colore_auto", ["nesting": true, "color": "auto"], items()),
            ("15_porzione_dettaglio_calibrata", ["nesting": false, "orient": "pdf", "stamp": true, "stamp_text": "custom",
                                                 "stamp_custom": "Prova localizzata", "stamp_rev": "B", "stamp_num": true,
                                                 "stamp_scale": true, "stamp_logo": true, "stamp_pos": "tr", "foldmarks": true],
             [["file": id, "page": 5, "copies": 1, "scale": "cal:50:0.5", "rot": 0,
               "details": [["cx": 300, "cy": 629, "r": 60, "k": 3, "tx": 900, "ty": 300]]],
              ["file": id, "page": 1, "copies": 1, "scale": "100", "rot": 0, "crop": [20, 20, 400, 250]]]),
            ("16_correzione_colore", ["nesting": false, "orient": "pdf"],
             [["file": id, "page": 1, "copies": 1, "scale": "pct:50", "rot": 0, "adj": [0.15, 1.3, 0.4]]]),
            ("20_come_immagine", ["nesting": false, "orient": "pdf"],
             [["file": id, "page": 1, "copies": 1, "scale": "pct:50", "rot": 0, "raster": true],
              ["file": id, "page": 4, "copies": 1, "scale": "pct:50", "rot": 0, "raster": true],
              ["file": id, "page": 4, "copies": 1, "scale": "pct:50", "rot": 0]]),
            ("22_ghigliottina_controllo_scala", ["nesting": true, "orient": "verticale", "guillotine": true, "scaleguard": true],
             [["file": id, "page": 2, "copies": 2, "scale": "pct:40", "rot": 0, "dscale": 100],
              ["file": id, "page": 1, "copies": 1, "scale": "pct:25", "rot": 0, "dscale": 50],
              ["file": id, "page": 5, "copies": 1, "scale": "pct:20", "rot": 0]]),
            ("23_colore_selettivo_sostitutiva", ["nesting": false, "orient": "pdf"],
             [["file": id, "page": 1, "copies": 1, "scale": "pct:50", "rot": 0, "zones": [[0, 0, 400, 300]]],
              ["file": id, "page": 1, "copies": 1, "scale": "100", "rot": 0, "crop": [90, 90, 320, 220], "reg": [100, 100, 300, 200]]]),
            ("26_evidenziatore_nuvola", ["nesting": false, "orient": "pdf"],
             [["file": id, "page": 1, "copies": 1, "scale": "pct:50", "rot": 0,
               "marks": [["k": 1, "w": 60, "p": [[100, 100], [400, 300], [700, 200]]], ["k": 0, "r": 1, "w": 1, "p": [[250, 150], [350, 260]]]],
               "clouds": [["r": [500, 350, 200, 120], "rev": "B"]]]]),
            ("04_rotazioni_specchi", ["nesting": false, "orient": "pdf"],
             items([1: ["rot": 90], 2: ["mh": true], 3: ["mv": true], 4: ["rot": 180, "mh": true], 5: ["scale": "fit:A3"]])),
        ]
        for (name, st, its) in cases {
            do {
                let lay = try api.handle("/api/layout", ["settings": st, "items": its]) as! [String: Any]
                let sheets = lay["sheets"] as! [[String: Any]]
                print(name, "fogli:", sheets.map { "\(Int(dnum($0["across"])))x\(Int(dnum($0["length"]))) \(dstr($0["color"]))" }, "riepilogo:", lay["summary"] ?? "")
                let ex = try api.job(["settings": st, "items": its, "commessa": "Prova " + name], export: true)
                let p = URL(fileURLWithPath: ex["path"] as! String)
                render(p, prefix: out.appendingPathComponent(name))
            } catch let e as LayoutError {
                print("ERRORE", name, e.message); fails += 1
            } catch {
                print("ERRORE", name, error); fails += 1
            }
        }
        do {
            let t = out.appendingPathComponent("05_prova_orientamento.pdf")
            try Composer.testSheet(to: t)
            render(t, prefix: out.appendingPathComponent("05_prova_orientamento"))
        } catch { print("ERRORE foglio di prova", error); fails += 1 }
        // livelli nascosti (OCG) e confronto PDFKit / CoreGraphics
        do {
            let content = "/OC /oc1 BDC 0 0 0 rg 0 0 400 300 re f EMC 1 0 0 RG 4 w 20 20 m 380 280 l S\n"
            let objs = ["<</Type/Catalog/Pages 2 0 R/OCProperties<</OCGs[5 0 R]/D<</OFF[5 0 R]/Order[5 0 R]>>>>>>",
                        "<</Type/Pages/Kids[3 0 R]/Count 1>>",
                        "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 300]/Resources<</Properties<</oc1 5 0 R>>>>/Contents 4 0 R>>",
                        "<</Length \(content.utf8.count)>>stream\n" + content + "endstream",
                        "<</Type/OCG/Name(Sfondo)>>"]
            var pdf = "%PDF-1.5\n", offs: [Int] = []
            for (i, o) in objs.enumerated() { offs.append(pdf.utf8.count); pdf += "\(i + 1) 0 obj\n" + o + "\nendobj\n" }
            let xref = pdf.utf8.count
            pdf += "xref\n0 6\n0000000000 65535 f \n" + offs.map { String(format: "%010d 00000 n \n", $0) }.joined()
            pdf += "trailer\n<</Size 6/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF\n"
            let u = out.appendingPathComponent("livelli.pdf")
            try? pdf.data(using: .ascii)!.write(to: u)
            if let f = LoadedPDF(url: u), let p = f.doc.page(at: 0), let cg = p.pageRef {
                func px(_ img: CGImage?) -> Int {
                    guard let img = img, let d = img.dataProvider?.data, let b = CFDataGetBytePtr(d) else { return -1 }
                    let x = img.width / 8, y = img.height * 7 / 8
                    return Int(b[y * img.bytesPerRow + x * (img.bitsPerPixel / 8)])
                }
                Composer.useKit = false
                let old = px(Adjust.image(p, cg, adj: [], maxPx: 400))
                Composer.useKit = true
                let new = px(Adjust.image(p, cg, adj: [], maxPx: 400))
                print("Livello nascosto: CoreGraphics \(old), PDFKit \(new) (255 = bianco)")
                print("Controllo livelli:", Checks.check(f).map { dstr($0["text"]) })
                if new < 200 { print("ERRORE: il livello nascosto viene stampato"); fails += 1 }
            }
            // stesse immagini con i due metodi sulle pagine di prova (anche ruotata)
            if let f = api.files[id] {
                for i in 0..<f.doc.pageCount {
                    guard let p = f.doc.page(at: i), let cg = p.pageRef else { continue }
                    Composer.useKit = false
                    let a = Adjust.image(p, cg, adj: [], maxPx: 300)
                    Composer.useKit = true
                    let b = Adjust.image(p, cg, adj: [], maxPx: 300)
                    var diff = 0.0, n = 0
                    if let a = a, let b = b, let da = a.dataProvider?.data, let db = b.dataProvider?.data,
                       let pa = CFDataGetBytePtr(da), let pb = CFDataGetBytePtr(db), a.width == b.width, a.height == b.height {
                        let len = min(CFDataGetLength(da), CFDataGetLength(db))
                        var j = 0; while j < len { diff += Double(abs(Int(pa[j]) - Int(pb[j]))); n += 1; j += 4 }
                    }
                    let m = n > 0 ? diff / Double(n) : 999
                    print(String(format: "Pagina %d: differenza PDFKit/CG %.2f", i + 1, m))
                    if m > 8 { print("ERRORE: PDFKit disegna la pagina in modo diverso"); fails += 1 }
                }
            }
        }
        // PDF di AutoCAD con maschere codificate in modo anomalo: originale e corretto
        do {
            let fx = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/autocad_smask.pdf")
            if FileManager.default.fileExists(atPath: fx.path) {
                for on in [false, true] {
                    PDFRepair.enabled = on
                    let r = api.addFile(fx)
                    let tag = on ? "corretto" : "originale"
                    print("AutoCAD \(tag):", (r["checks"] as? [[String: Any]])?.map { dstr($0["text"]) } ?? r)
                    guard let f = api.files[dstr(r["id"])], let p = f.doc.page(at: 0), let cg = p.pageRef else { fails += 1; continue }
                    if on { try? FileManager.default.copyItem(at: f.url, to: out.appendingPathComponent("21_autocad_corretto.pdfx")) }
                    if on {
                        let t = String(data: (try? Data(contentsOf: f.url)) ?? Data(), encoding: .isoLatin1) ?? ""
                        let ok = f.url != fx && t.contains("/Mask [0 0 0 0 0 0]")
                        print("  maschera sostituita:", ok)
                        if !ok { print("ERRORE: correzione AutoCAD non applicata"); fails += 1 }
                    }
                    // punto trasparente (in alto a sinistra) e punto verde
                    func px(_ img: CGImage?, _ fx: Double, _ fy: Double) -> String {
                        guard let img = img, let d = img.dataProvider?.data, let b = CFDataGetBytePtr(d) else { return "?" }
                        let x = Int(Double(img.width) * fx), y = Int(Double(img.height) * fy), o = y * img.bytesPerRow + x * (img.bitsPerPixel / 8)
                        return "\(b[o]),\(b[o + 1]),\(b[o + 2])"
                    }
                    let img = Adjust.image(p, cg, adj: [], maxPx: 1200)
                    print("  come immagine: trasparente \(px(img, 0.04, 0.1)) · verde \(px(img, 0.3, 0.5))")
                    let st: [String: Any] = ["nesting": false, "orient": "pdf", "ptype": "rotolo"]
                    // foglio composto: PDF -> immagine
                    let items: [[String: Any]] = [["file": dstr(r["id"]), "page": 1, "copies": 1, "scale": "100"]]
                    let pdfOut = out.appendingPathComponent("21_autocad_\(tag)_composto.pdf")
                    do {
                        let (refs, pieces) = try api.refs(items, api.merged(["settings": st, "items": items]))
                        let sheets = try Layout.layout(pieces, api.merged(["settings": st, "items": items]))
                        try Composer.build(sheets, refs: refs, st: api.merged(["settings": st, "items": items]), to: pdfOut, label: "")
                        try? FileManager.default.copyItem(at: pdfOut, to: pdfOut.appendingPathExtension("x"))
                        if let d2 = PDFDocument(url: pdfOut), let p2 = d2.page(at: 0), let cg2 = p2.pageRef {
                            let i2 = Adjust.image(p2, cg2, adj: [], maxPx: 1200)
                            print("  foglio composto: trasparente \(px(i2, 0.06, 0.15)) · verde \(px(i2, 0.3, 0.5))")
                        }
                    } catch { print("  errore composizione", error) }
                }
                PDFRepair.enabled = true
            } else { print("manca Tests/autocad_smask.pdf") }
        }
        // prova A4 intelligente, Magic Layout, X-Ray
        do {
            func H2(_ p: String, _ d: [String: Any]) -> [String: Any] {
                do { return (try api.handle(p, d) as? [String: Any]) ?? [:] } catch let e as LayoutError { return ["error": e.message] } catch { return ["error": "\(error)"] }
            }
            let sp = H2("/api/smartproof", ["settings": ["ptype": "rotolo"], "items": [["file": id, "page": 1, "copies": 1, "scale": "100"]]])
            print("Prova A4:", (sp["zones"] as? [[String: Any]])?.map { "\($0["kind"] ?? "")" } ?? sp)
            if let u = api.files[dstr(sp["id"])]?.url { render(u, prefix: out.appendingPathComponent("24_prova_A4")) } else { fails += 1 }
            let mg = H2("/api/magic", ["items": (1...5).map { ["file": id, "page": $0] }, "options": ["format": "A2", "title": "Concorso di prova", "project": "2026-14"]])
            print("Magic Layout varianti:", mg["n"] ?? mg)
            if let u = api.files[dstr(mg["id"])]?.url { render(u, prefix: out.appendingPathComponent("25_magic")) } else { fails += 1 }
            let xr = H2("/api/xray", ["file": id, "page": 1])
            print("X-Ray: immagini \((xr["images"] as? [Any])?.count ?? -1), testi \(xr["ntexts"] ?? -1), tracciati \(xr["paths"] ?? -1), font \(xr["fonts"] ?? "")")
            if xr["paths"] == nil { fails += 1 }
            if let fx2 = api.files.values.first(where: { $0.url.lastPathComponent.contains("autocad") }), let p = fx2.doc.page(at: 0) {
                let x2 = XRay.scan(p)
                print("X-Ray AutoCAD:", x2["images"] ?? "", "trasparenze", x2["transp"] ?? "")
            }
        }
        // togli prezzi, livelli, PDF immagine
        do {
            let pu = out.appendingPathComponent("computo.pdf")
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            if let c = CGContext(pu as CFURL, mediaBox: &box, nil) {
                c.beginPDFPage(nil)
                let rows = ["Descrizione                      Quantità    Prezzo unitario    Importo",
                            "Muratura in blocchi              125,40      45,00              5.643,00",
                            "Intonaco                         210,00      18,50              3.885,00",
                            "TOTALE LAVORI                                                   € 9.528,00"]
                for (i, r) in rows.enumerated() { Composer.drawText(c, r, at: CGPoint(x: 40, y: 780 - CGFloat(i) * 24), size: 10) }
                c.endPDFPage(); c.closePDF()
            }
            let rr = api.addFile(pu)
            if let f = api.files[dstr(rr["id"])] {
                let found = Prices.find(f, alsoPercent: false)
                print("Togli prezzi:", found[1]?.count ?? 0, "zone", found[1] ?? [])
                if (found[1]?.count ?? 0) < 5 { print("ERRORE: prezzi non trovati"); fails += 1 }
            }
            let lv = out.appendingPathComponent("livelli.pdf")
            print("Livelli:", Layers.list(lv))
            if let nu = Layers.apply(lv, off: []), let d = PDFDocument(url: nu), let p = d.page(at: 0), let cg = p.pageRef {
                let img = Adjust.image(p, cg, adj: [], maxPx: 400)
                var px = -1
                if let i2 = img, let dd = i2.dataProvider?.data, let b = CFDataGetBytePtr(dd) { px = Int(b[(i2.height * 7 / 8) * i2.bytesPerRow + (i2.width / 8) * 4]) }
                print("Livello acceso: pixel", px, "(0 = nero, il livello di sfondo ora si vede)")
                if px > 50 { print("ERRORE: livello non acceso"); fails += 1 }
                try? FileManager.default.copyItem(at: nu, to: out.appendingPathComponent("27_livelli_acceso.pdfx"))
            } else { print("ERRORE: livelli non applicati"); fails += 1 }
            if let src = api.files[id]?.url {
                do {
                    let fl = try Protect.flatten(src, dpi: 100, watermark: "Copia per consultazione — prova", lock: true)
                    let d = PDFDocument(url: fl)
                    print("PDF immagine:", d?.pageCount ?? 0, "pagine, bloccato:", d?.allowsCopying == false, "testo:", (d?.page(at: 0)?.string ?? "").count, "caratteri")
                    render(fl, prefix: out.appendingPathComponent("28_pdf_immagine"))
                    if (d?.page(at: 0)?.string ?? "").count > 0 { print("ERRORE: il PDF immagine contiene ancora testo"); fails += 1 }
                } catch { print("ERRORE PDF immagine", error); fails += 1 }
            }
        }
        // varianti, rilegatura a libretto, origami, anteprima reale
        do {
            func H(_ p: String, _ d: [String: Any]) -> [String: Any] {
                do { return (try api.handle(p, d) as? [String: Any]) ?? [:] } catch let e as LayoutError { return ["error": e.message] } catch { return ["error": "\(error)"] }
            }
            for m in ["gru", "aeroplano", "rana", "barchetta"] {
                let r = H("/api/origami", ["model": m, "paper": "A4"])
                if let pth = (api.files[dstr(r["id"])]?.url) { render(pth, prefix: out.appendingPathComponent("17_origami_" + m)) }
                else { print("ERRORE origami", m, r); fails += 1 }
            }
            let v = H("/api/variants", ["file": id, "page": 1, "format": "A3", "crop": [0, 0, 500, 350]])
            if let pth = api.files[dstr(v["id"])]?.url { render(pth, prefix: out.appendingPathComponent("18_varianti")) } else { print("ERRORE varianti", v); fails += 1 }
            let its: [[String: Any]] = (1...5).map { ["file": id, "page": $0] }
            let b = H("/api/binding", ["items": its, "options": ["cover": true, "title": "Progetto di prova", "project": "2026-14",
                                                                         "dividers": true, "odd": true, "booklet": true, "format": "A4"]])
            print("Libretto:", b["n"] ?? b)
            if let pth = api.files[dstr(b["id"])]?.url { render(pth, prefix: out.appendingPathComponent("19_libretto")) } else { fails += 1 }
            let rr = H("/api/render", ["settings": ["nesting": false, "orient": "pdf", "ptype": "rotolo"],
                                                "items": [["file": id, "page": 2, "copies": 1, "scale": "100"]], "sheet": 0, "px": 600])
            print("Anteprima reale:", (dstr(rr["img"]).count > 1000) ? "OK" : "ERRATA \(rr)")
            if dstr(rr["img"]).count < 1000 { fails += 1 }
        }
        // immagini: 7 foto finte di proporzioni diverse, impaginate 4 per A4 e 6 per A3
        var imgs: [URL] = []
        let sizes: [(Int, Int)] = [(1600, 1200), (1200, 1600), (1920, 1080), (1000, 1000), (1600, 1200), (800, 1200), (2000, 1000)]
        let cols: [NSColor] = [.systemBlue, .systemPink, .systemYellow, .darkGray, .systemTeal, .systemOrange, .systemPurple]
        for (k, sz) in sizes.enumerated() {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: sz.0, pixelsHigh: sz.1, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            cols[k].setFill(); NSRect(x: 0, y: 0, width: sz.0, height: sz.1).fill()
            NSColor.white.setStroke()
            let pth = NSBezierPath(); pth.lineWidth = 20
            pth.move(to: .zero); pth.line(to: NSPoint(x: sz.0, y: sz.1)); pth.stroke()
            ("FOTO \(k + 1)" as NSString).draw(at: NSPoint(x: 40, y: sz.1 - 200),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 140), .foregroundColor: NSColor.white])
            NSGraphicsContext.restoreGraphicsState()
            let u = out.appendingPathComponent("foto_\(k + 1).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: u)
            imgs.append(u)
        }
        for (name, per, fmt) in [("06_immagini_4xA4", 4, "A4"), ("07_immagini_6xA3", 6, "A3")] {
            var o = ImageSheet.Options(); o.perPage = per; o.format = fmt
            let pdf = out.appendingPathComponent(name + ".pdf")
            do {
                let n = try ImageSheet.build(imgs, o, to: pdf)
                print(name, "pagine:", n)
                render(pdf, prefix: out.appendingPathComponent(name))
            } catch { print("ERRORE", name, error); fails += 1 }
        }
        for (name, tpl, fmt) in [("13_modello_presentazione_A3", "presentazione", "A3"), ("14_modello_cartiglio_A2", "cartiglio", "A2")] {
            var o = ImageSheet.Options(); o.template = tpl; o.format = fmt; o.orient = "orizzontale"; o.perPage = 4
            o.title = "Viste del soggiorno"; o.project = "2026-14 Concessionaria JLR"; o.logo = "Logo-signorotto"
            let pdf = out.appendingPathComponent(name + ".pdf")
            do {
                let n = try ImageSheet.build(imgs, o, to: pdf)
                print(name, "pagine:", n)
                render(pdf, prefix: out.appendingPathComponent(name))
            } catch { print("ERRORE", name, error); fails += 1 }
        }
        for u in imgs { try? FileManager.default.removeItem(at: u) }

        // IPP: richiesta ben formata e lettura di una risposta finta
        let parsed = IPP.parse(Data([2, 0, 0, 0, 0, 0, 0, 1, 0x01, 0x04,
                                     0x23, 0, 13] + Array("printer-state".utf8) + [0, 4, 0, 0, 0, 3] + [0x03]))
        print("IPP:", IPP.summarize(parsed.attrs)["state"] ?? "?")
        print(fails == 0 ? "SELFTEST OK" : "SELFTEST CON ERRORI: \(fails)")
        return fails == 0 ? 0 : 1
    }
}
