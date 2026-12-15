import Foundation
import Compression

/// Correzione dei PDF di AutoCAD (pdfplot) che salvano le immagini trasparenti con filtri a catena
/// (/FlateDecode /ASCII85Decode per la maschera, /FlateDecode /DCTDecode per il colore) e qualche byte di troppo.
/// Alcuni motori di stampa di macOS scartano la maschera: le zone trasparenti escono nere.
/// La correzione aggiunge in coda al file (aggiornamento incrementale) le stesse immagini codificate in modo semplice.
enum PDFRepair {
    static var enabled = true

    struct Fix { let num: Int; let gen: Int; let dict: String; let body: Data }

    static func repairIfNeeded(_ url: URL) -> (url: URL, count: Int)? {
        guard enabled, let data = try? Data(contentsOf: url), data.count > 0,
              let text = String(data: data, encoding: .isoLatin1) else { return nil }
        // controllo veloce
        guard text.contains("ASCII85Decode") || text.range(of: "/FlateDecode\\s*/DCTDecode", options: .regularExpression) != nil else { return nil }
        let ns = text as NSString
        guard let objRe = try? NSRegularExpression(pattern: "(\\d+)\\s+(\\d+)\\s+obj\\b", options: []) else { return nil }
        var fixes: [Fix] = []
        for m in objRe.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let start = m.range.location + m.range.length
            let endobj = ns.range(of: "endobj", options: [], range: NSRange(location: start, length: ns.length - start))
            if endobj.location == NSNotFound { continue }
            let streamR = ns.range(of: "stream", options: [], range: NSRange(location: start, length: endobj.location - start))
            if streamR.location == NSNotFound { continue }
            let dict = ns.substring(with: NSRange(location: start, length: streamR.location - start))
            guard dict.range(of: "/Subtype\\s*/Image", options: .regularExpression) != nil,
                  let fr = dict.range(of: "/Filter\\s*\\[([^\\]]*)\\]", options: .regularExpression) else { continue }
            let filters = dict[fr].components(separatedBy: "/").dropFirst(2).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \r\n\t]")) }
            guard filters.count >= 2, filters[0] == "FlateDecode" else { continue }
            // dati grezzi tra "stream" e "endstream"
            var s = streamR.location + streamR.length
            if s < ns.length, ns.character(at: s) == 13 { s += 1 }
            if s < ns.length, ns.character(at: s) == 10 { s += 1 }
            let es = ns.range(of: "endstream", options: [], range: NSRange(location: s, length: endobj.location - s))
            if es.location == NSNotFound { continue }
            var e = es.location
            if e > s, ns.character(at: e - 1) == 10 { e -= 1 }
            if e > s, ns.character(at: e - 1) == 13 { e -= 1 }
            // con /Length diretto usiamo quello, è più preciso
            if let lr = dict.range(of: "/Length\\s+(\\d+)\\b(?!\\s+\\d+\\s+R)", options: .regularExpression) {
                let n = Int(dict[lr].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) ?? 0
                if n > 0 && s + n <= ns.length { e = s + n }
            }
            var bytes = data.subdata(in: s..<e)
            var final = ""
            var ok = true
            for f in filters {
                switch f {
                case "FlateDecode": if let d = inflate(bytes) { bytes = d } else { ok = false }
                case "ASCII85Decode": if let d = ascii85(bytes) { bytes = d } else { ok = false }
                case "DCTDecode": final = "DCTDecode"
                default: ok = false
                }
                if !ok || !final.isEmpty { break }
            }
            guard ok else { continue }
            func num(_ k: String) -> Int {
                guard let r = dict.range(of: "/" + k + "\\s+(\\d+)", options: .regularExpression) else { return 0 }
                return Int(dict[r].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) ?? 0
            }
            var newFilter: String
            if final == "DCTDecode" {
                newFilter = "/DCTDecode"
            } else {
                let w = num("Width"), h = num("Height"), bpc = max(1, num("BitsPerComponent"))
                var comps = 0
                if dict.contains("/DeviceGray") { comps = 1 } else if dict.contains("/DeviceRGB") { comps = 3 } else if dict.contains("/DeviceCMYK") { comps = 4 }
                if comps > 0 && w > 0 && h > 0 {
                    let need = (w * comps * bpc + 7) / 8 * h
                    if bytes.count > need { bytes = bytes.subdata(in: 0..<need) }
                    else if bytes.count < need { bytes.append(Data(count: need - bytes.count)) }
                }
                guard let z = deflate(bytes) else { continue }
                bytes = z
                newFilter = "/FlateDecode"
            }
            var nd = dict
            nd = nd.replacingOccurrences(of: "/Filter\\s*\\[[^\\]]*\\]", with: "/Filter " + newFilter, options: .regularExpression)
            nd = nd.replacingOccurrences(of: "/DecodeParms\\s*\\[[^\\]]*\\]", with: "", options: .regularExpression)
            nd = nd.replacingOccurrences(of: "/Length\\s+\\d+(\\s+\\d+\\s+R)?", with: "/Length \(bytes.count)", options: .regularExpression)
            fixes.append(Fix(num: Int(ns.substring(with: m.range(at: 1))) ?? 0, gen: Int(ns.substring(with: m.range(at: 2))) ?? 0,
                             dict: nd.trimmingCharacters(in: .whitespacesAndNewlines), body: bytes))
        }
        guard !fixes.isEmpty else { return nil }
        // aggiornamento incrementale (solo con tabella xref classica)
        guard let tr = text.range(of: "trailer", options: .backwards),
              let sx = text.range(of: "startxref\\s+(\\d+)", options: [.regularExpression, .backwards]) else { return nil }
        let prev = text[sx].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        let trailer = String(text[tr.upperBound..<sx.lowerBound])
        func ref(_ k: String) -> String? {
            guard let r = trailer.range(of: "/" + k + "\\s+\\d+\\s+\\d+\\s+R", options: .regularExpression) else { return nil }
            return String(trailer[r])
        }
        guard let root = ref("Root"),
              let sizeR = trailer.range(of: "/Size\\s+\\d+", options: .regularExpression) else { return nil }
        var out = data
        if out.last != 10 { out.append(10) }
        var offsets: [(Int, Int, Int)] = []
        for f in fixes.sorted(by: { $0.num < $1.num }) {
            offsets.append((f.num, f.gen, out.count))
            out.append("\(f.num) \(f.gen) obj\n\(f.dict)\nstream\n".data(using: .isoLatin1)!)
            out.append(f.body)
            out.append("\nendstream\nendobj\n".data(using: .isoLatin1)!)
        }
        let xref = out.count
        var x = "xref\n"
        for (n, g, o) in offsets { x += "\(n) 1\n" + String(format: "%010d %05d n \n", o, g) }
        x += "trailer\n<< " + String(trailer[sizeR]) + " " + root + (ref("Info").map { " " + $0 } ?? "") + " /Prev \(prev) >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(x.data(using: .isoLatin1)!)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PrintPlus-corretti")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(UUID().uuidString.prefix(8) + "_" + url.lastPathComponent)
        do { try out.write(to: dest) } catch { return nil }
        return (dest, fixes.count)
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
