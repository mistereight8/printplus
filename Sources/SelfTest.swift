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
             [["file": id, "page": 1, "copies": 1, "scale": "pct:50", "rot": 0, "raster": true]]),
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
