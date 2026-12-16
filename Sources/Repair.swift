import Foundation
import Compression
import CoreGraphics
import ImageIO

/// Correzione dei PDF di AutoCAD (pdfplot) con campiture semitrasparenti salvate come immagini:
/// il colore è nero dove l'immagine è trasparente e solo la maschera (/SMask) lo nasconde.
/// Alcuni sistemi di stampa (Mojave + plotter) ignorano la maschera e le campiture escono nere.
/// La correzione:
///  1. fonde ogni immagine con la sua maschera sul bianco e rende trasparente solo il nero puro
///     (/Mask a chiave di colore, PDF 1.3, gestita da qualunque stampante);
///  2. sposta il disegno di quelle immagini all'inizio della pagina, sotto tutte le linee.
/// Le modifiche sono aggiunte in coda al file (aggiornamento incrementale): il resto resta identico.
enum PDFRepair {
    static var enabled = true

    struct Obj { let num: Int; let gen: Int; let dict: String; let body: Range<Int>? }
    struct Fix { let num: Int; let gen: Int; let dict: String; let body: Data }

    static func repairIfNeeded(_ url: URL) -> (url: URL, count: Int)? {
        guard enabled, let data = try? Data(contentsOf: url), data.count > 0,
              let text = String(data: data, encoding: .isoLatin1) else { return nil }
        guard text.contains("/SMask") else { return nil }
        let autocad = text.contains("AutoCAD") || text.contains("pdfplot") || text.contains("ASCII85Decode")
        guard autocad else { return nil }
        let objs = parse(data, text)
        var byNum: [Int: Obj] = [:]
        for o in objs { byNum[o.num] = o }
        var fixes: [Fix] = []
        var flattened = Set<Int>()
        for o in objs {
            guard o.body != nil, o.dict.range(of: "/Subtype\\s*/Image", options: .regularExpression) != nil,
                  let sm = o.dict.range(of: "/SMask\\s+(\\d+)\\s+(\\d+)\\s+R", options: .regularExpression),
                  o.dict.contains("/DeviceRGB"), int(o.dict, "BitsPerComponent") == 8 else { continue }
            let smNum = Int(o.dict[sm].components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }.first ?? "") ?? -1
            guard let m = byNum[smNum], m.body != nil, m.dict.contains("/DeviceGray"), int(m.dict, "BitsPerComponent") == 8 else { continue }
            let W = int(o.dict, "Width"), H = int(o.dict, "Height")
            guard W > 0, H > 0, int(m.dict, "Width") == W, int(m.dict, "Height") == H else { continue }
            guard let rgb = decodeRGB(o, data, W, H), var alpha = decodeRaw(m, data) else { continue }
            if alpha.count < W * H { alpha.append(Data(count: W * H - alpha.count)) }
            // fusione sul bianco
            var out = Data(count: W * H * 3)
            out.withUnsafeMutableBytes { (op: UnsafeMutableRawBufferPointer) in
                rgb.withUnsafeBytes { (cp: UnsafeRawBufferPointer) in
                    alpha.withUnsafeBytes { (ap: UnsafeRawBufferPointer) in
                        let o8 = op.bindMemory(to: UInt8.self), c8 = cp.bindMemory(to: UInt8.self), a8 = ap.bindMemory(to: UInt8.self)
                        for i in 0..<(W * H) {
                            let a = Int(a8[i])
                            if a == 0 { o8[3 * i] = 0; o8[3 * i + 1] = 0; o8[3 * i + 2] = 0; continue }
                            for k in 0..<3 {
                                let v = (255 * (255 - a) + Int(c8[3 * i + k]) * a + 127) / 255
                                o8[3 * i + k] = UInt8(max(1, min(255, v)))
                            }
                        }
                    }
                }
            }
            guard let z = deflate(out) else { continue }
            var nd = o.dict
            nd = nd.replacingOccurrences(of: "/Filter\\s*(\\[[^\\]]*\\]|/\\w+)", with: "/Filter /FlateDecode", options: .regularExpression)
            nd = nd.replacingOccurrences(of: "/DecodeParms\\s*(\\[[^\\]]*\\]|<<[^>]*>>|null)", with: "", options: .regularExpression)
            nd = nd.replacingOccurrences(of: "/SMask\\s+\\d+\\s+\\d+\\s+R", with: "/Mask [0 0 0 0 0 0]", options: .regularExpression)
            nd = nd.replacingOccurrences(of: "/Length\\s+\\d+(\\s+\\d+\\s+R)?", with: "/Length \(z.count)", options: .regularExpression)
            fixes.append(Fix(num: o.num, gen: o.gen, dict: nd.trimmingCharacters(in: .whitespacesAndNewlines), body: z))
            flattened.insert(o.num)
        }
        guard !fixes.isEmpty else { return nil }
        // contenuti delle pagine: le immagini corrette vanno sotto tutte le linee
        for o in objs where o.dict.range(of: "/Type\\s*/Page\\b", options: .regularExpression) != nil {
            // /Contents N G R oppure /Contents [N G R ...]: si uniscono, si riordinano e si riscrivono nel primo
            var refs: [Int] = []
            if let cr = o.dict.range(of: "/Contents\\s*\\[[^\\]]*\\]", options: .regularExpression) ?? o.dict.range(of: "/Contents\\s+\\d+\\s+\\d+\\s+R", options: .regularExpression),
               let re = try? NSRegularExpression(pattern: "(\\d+)\\s+\\d+\\s+R", options: []) {
                let part = String(o.dict[cr]), pn = part as NSString
                refs = re.matches(in: part, options: [], range: NSRange(location: 0, length: pn.length)).compactMap { Int(pn.substring(with: $0.range(at: 1))) }
            }
            let streams = refs.compactMap { byNum[$0] }
            guard !streams.isEmpty, streams.count == refs.count else { continue }
            var whole = ""
            var ok = true
            for c in streams {
                guard c.body != nil, let raw = decodeRaw(c, data), let s = String(data: raw, encoding: .isoLatin1) else { ok = false; break }
                whole += s + "\n"
            }
            guard ok, let moved = moveImagesDown(whole), let nb = moved.data(using: .isoLatin1), let z = deflate(nb) else { continue }
            for (i, c) in streams.enumerated() {
                let body = i == 0 ? z : (deflate(Data(" ".utf8)) ?? Data())
                fixes.append(Fix(num: c.num, gen: c.gen, dict: "<< /Length \(body.count) /Filter /FlateDecode >>", body: body))
            }
        }
        guard let dest = appendUpdate(data, text, fixes, name: url.lastPathComponent) else { return nil }
        return (dest, flattened.count)
    }

    /// Sposta i blocchi «q … W n [/OC … BDC] q … cm /Img Do Q [EMC] Q» subito dopo la trasformazione iniziale.
    static func moveImagesDown(_ s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "q\\s+[^qQ]*?W\\s+n\\s*(?:/OC\\s+/\\w+\\s+BDC\\s*)?q\\s+[\\d.\\s\\-]+cm\\s+/[\\w.]+\\s+Do\\s+Q\\s*(?:EMC\\s*)?Q\\s*",
                                                options: []) else { return nil }
        let ns = s as NSString
        let ms = re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
        guard !ms.isEmpty else { return nil }
        let blocks = ms.map { ns.substring(with: $0.range) }.joined(separator: "\n")
        let rest = re.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
        var cut = rest.startIndex
        if let r = rest.range(of: "^\\s*[\\d.\\-]+\\s+[\\d.\\-]+\\s+[\\d.\\-]+\\s+[\\d.\\-]+\\s+[\\d.\\-]+\\s+[\\d.\\-]+\\s+cm\\s*", options: .regularExpression) {
            cut = r.upperBound
        }
        return String(rest[..<cut]) + "\n" + blocks + "\n" + String(rest[cut...])
    }

    // MARK: - lettura degli oggetti

    static func int(_ dict: String, _ k: String) -> Int {
        guard let r = dict.range(of: "/" + k + "\\s+(\\d+)\\b(?!\\s+\\d+\\s+R)", options: .regularExpression) else { return 0 }
        return Int(dict[r].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) ?? 0
    }

    static func parse(_ data: Data, _ text: String) -> [Obj] {
        guard let re = try? NSRegularExpression(pattern: "(\\d+)\\s+(\\d+)\\s+obj\\b", options: []) else { return [] }
        let ns = text as NSString
        var out: [Obj] = []
        for m in re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let start = m.range.location + m.range.length
            let endobj = ns.range(of: "endobj", options: [], range: NSRange(location: start, length: ns.length - start))
            if endobj.location == NSNotFound { continue }
            let num = Int(ns.substring(with: m.range(at: 1))) ?? -1, gen = Int(ns.substring(with: m.range(at: 2))) ?? 0
            let streamR = ns.range(of: "stream", options: [], range: NSRange(location: start, length: endobj.location - start))
            if streamR.location == NSNotFound {
                out.append(Obj(num: num, gen: gen, dict: ns.substring(with: NSRange(location: start, length: endobj.location - start)), body: nil))
                continue
            }
            let dict = ns.substring(with: NSRange(location: start, length: streamR.location - start))
            var s = streamR.location + streamR.length
            if s < ns.length, ns.character(at: s) == 13 { s += 1 }
            if s < ns.length, ns.character(at: s) == 10 { s += 1 }
            let es = ns.range(of: "endstream", options: [], range: NSRange(location: s, length: endobj.location - s))
            if es.location == NSNotFound { continue }
            var e = es.location
            if e > s, ns.character(at: e - 1) == 10 { e -= 1 }
            if e > s, ns.character(at: e - 1) == 13 { e -= 1 }
            let n = int(dict, "Length")
            if n > 0 && s + n <= ns.length && s + n <= es.location { e = s + n }
            out.append(Obj(num: num, gen: gen, dict: dict, body: s..<e))
        }
        return out
    }

    static func filters(_ dict: String) -> [String] {
        if let fr = dict.range(of: "/Filter\\s*\\[([^\\]]*)\\]", options: .regularExpression) {
            return dict[fr].components(separatedBy: "/").dropFirst(2).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \r\n\t]")) }
        }
        if let fr = dict.range(of: "/Filter\\s*/\\w+", options: .regularExpression) {
            return [String(dict[fr].components(separatedBy: "/").last ?? "")]
        }
        return []
    }

    /// Applica i filtri; si ferma su DCTDecode (restituisce il JPEG). nil se un filtro non è gestito.
    static func decodeChain(_ o: Obj, _ data: Data) -> (Data, Bool)? {
        guard let r = o.body else { return nil }
        var b = data.subdata(in: r)
        for f in filters(o.dict) {
            switch f {
            case "FlateDecode": guard let d = inflate(b) else { return nil }; b = d
            case "ASCII85Decode": guard let d = ascii85(b) else { return nil }; b = d
            case "DCTDecode": return (b, true)
            default: return nil
            }
        }
        return (b, false)
    }

    static func decodeRaw(_ o: Obj, _ data: Data) -> Data? {
        guard let r = decodeChain(o, data), !r.1 else { return nil }
        return r.0
    }

    static func decodeRGB(_ o: Obj, _ data: Data, _ W: Int, _ H: Int) -> Data? {
        guard let res = decodeChain(o, data) else { return nil }
        let (b, jpeg) = res
        if !jpeg { return b.count >= W * H * 3 ? b : nil }
        guard let src = CGImageSourceCreateWithData(b as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let p = ctx.data else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        var out = Data(count: W * H * 3)
        let src4 = p.bindMemory(to: UInt8.self, capacity: W * H * 4)
        out.withUnsafeMutableBytes { (op: UnsafeMutableRawBufferPointer) in
            let o8 = op.bindMemory(to: UInt8.self)
            for i in 0..<(W * H) { o8[3 * i] = src4[4 * i]; o8[3 * i + 1] = src4[4 * i + 1]; o8[3 * i + 2] = src4[4 * i + 2] }
        }
        return out
    }

    // MARK: - scrittura

    static func appendUpdate(_ data: Data, _ text: String, _ fixes: [Fix], name: String) -> URL? {
        return write(data, text, fixes.map { ($0.num, $0.gen, $0.dict, Optional($0.body)) }, name: name)
    }

    /// Oggetti semplici (non stream) riscritti in coda al file.
    static func appendObjects(_ data: Data, _ text: String, _ objs: [(Int, Int, String)], name: String) -> URL? {
        return write(data, text, objs.map { ($0.0, $0.1, $0.2, nil) }, name: name)
    }

    static func write(_ data: Data, _ text: String, _ fixes: [(Int, Int, String, Data?)], name: String) -> URL? {
        guard let tr = text.range(of: "trailer", options: .backwards),
              let sx = text.range(of: "startxref\\s+(\\d+)", options: [.regularExpression, .backwards]),
              tr.upperBound < sx.lowerBound else { return nil }
        let prev = text[sx].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        let trailer = String(text[tr.upperBound..<sx.lowerBound])
        func ref(_ k: String) -> String? {
            guard let r = trailer.range(of: "/" + k + "\\s+\\d+\\s+\\d+\\s+R", options: .regularExpression) else { return nil }
            return String(trailer[r])
        }
        guard let root = ref("Root"), let sizeR = trailer.range(of: "/Size\\s+\\d+", options: .regularExpression) else { return nil }
        var out = data
        if out.last != 10 { out.append(10) }
        var offsets: [(Int, Int, Int)] = []
        for f in fixes.sorted(by: { $0.0 < $1.0 }) {
            offsets.append((f.0, f.1, out.count))
            if let body = f.3 {
                out.append("\(f.0) \(f.1) obj\n\(f.2)\nstream\n".data(using: .isoLatin1)!)
                out.append(body)
                out.append("\nendstream\nendobj\n".data(using: .isoLatin1)!)
            } else {
                out.append("\(f.0) \(f.1) obj\n\(f.2)\nendobj\n".data(using: .isoLatin1)!)
            }
        }
        let xref = out.count
        var x = "xref\n"
        for (n, g, o) in offsets { x += "\(n) 1\n" + String(format: "%010d %05d n \n", o, g) }
        x += "trailer\n<< " + String(trailer[sizeR]) + " " + root + (ref("Info").map { " " + $0 } ?? "") + " /Prev \(prev) >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(x.data(using: .isoLatin1)!)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PrintPlus-corretti")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(String(UUID().uuidString.prefix(8)) + "_" + name)
        do { try out.write(to: dest) } catch { return nil }
        return dest
    }

    // MARK: - decodifiche

    static func ascii85(_ d: Data) -> Data? {
        var out = Data(); out.reserveCapacity(d.count * 4 / 5 + 4)
        var group: [UInt32] = []
        var i = d.startIndex
        if d.count >= 2, d[i] == 60, d[i + 1] == 126 { i += 2 }   // "<~"
        func flush(_ g: [UInt32], _ n: Int) {
            var v: UInt32 = 0
            for c in g { v = v &* 85 &+ c }
            let b = [UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)]
            out.append(contentsOf: b[0..<n])
        }
        while i < d.endIndex {
            let c = d[i]; i += 1
            if c == 126 { break }                         // "~>"
            if c <= 32 { continue }
            if c == 122 && group.isEmpty { out.append(contentsOf: [0, 0, 0, 0]); continue }   // "z"
            guard c >= 33 && c <= 117 else { return nil }
            group.append(UInt32(c - 33))
            if group.count == 5 { flush(group, 4); group.removeAll(keepingCapacity: true) }
        }
        if !group.isEmpty {
            let n = group.count - 1
            while group.count < 5 { group.append(84) }
            flush(group, n)
        }
        return out
    }

    static func run(_ input: Data, _ op: compression_stream_operation) -> Data? {
        let ptr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { ptr.deallocate() }
        guard compression_stream_init(ptr, op, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(ptr) }
        let bufSize = 1 << 20
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
        defer { buf.deallocate() }
        var out = Data()
        var status = COMPRESSION_STATUS_OK
        input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { status = COMPRESSION_STATUS_ERROR; return }
            ptr.pointee.src_ptr = base
            ptr.pointee.src_size = input.count
            repeat {
                ptr.pointee.dst_ptr = buf
                ptr.pointee.dst_size = bufSize
                status = compression_stream_process(ptr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(buf, count: bufSize - ptr.pointee.dst_size)
            } while status == COMPRESSION_STATUS_OK
        }
        return status == COMPRESSION_STATUS_END ? out : (out.isEmpty ? nil : out)
    }

    /// zlib (con intestazione) -> dati
    static func inflate(_ d: Data) -> Data? {
        guard d.count > 2 else { return nil }
        let cmf = d[d.startIndex]
        let body = (cmf & 0x0F) == 8 ? d.subdata(in: (d.startIndex + 2)..<d.endIndex) : d
        return run(body, COMPRESSION_STREAM_DECODE)
    }

    /// dati -> zlib con intestazione e adler32
    static func deflate(_ d: Data) -> Data? {
        guard let raw = run(d, COMPRESSION_STREAM_ENCODE) else { return nil }
        var a: UInt32 = 1, b: UInt32 = 0
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var i = 0
            let n = p.count
            while i < n {
                let end = min(n, i + 5552)
                while i < end { a = a &+ UInt32(p[i]); b = b &+ a; i += 1 }
                a %= 65521; b %= 65521
            }
        }
        var out = Data([0x78, 0x9C])
        out.append(raw)
        out.append(contentsOf: [UInt8(b >> 8), UInt8(b & 255), UInt8(a >> 8), UInt8(a & 255)])
        return out
    }
}
