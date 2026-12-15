// Scontorno con la segmentazione del soggetto di macOS 14+ (la stessa di «Solleva il soggetto» in Foto).
// Uso: swift tools/cutout.swift <cartella-uscita> <immagini...>
import Foundation
import Vision
import CoreImage
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args[1])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let ctx = CIContext()
func save(_ img: CIImage, _ url: URL) {
    guard let cg = ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!),
          let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { print("errore", url.path); return }
    CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d)
}
for p in args.dropFirst(2) {
    let u = URL(fileURLWithPath: p), name = u.deletingPathExtension().lastPathComponent
    guard let src = CIImage(contentsOf: u) else { print("non leggibile", p); continue }
    let h = VNImageRequestHandler(url: u)
    let req = VNGenerateForegroundInstanceMaskRequest()
    do {
        try h.perform([req])
        guard let r = req.results?.first else { print(name, ": nessun soggetto"); continue }
        print(name, ": soggetti trovati", r.allInstances.count)
        let all = try r.generateMaskedImage(ofInstances: r.allInstances, from: h, croppedToInstancesExtent: false)
        save(CIImage(cvPixelBuffer: all), outDir.appendingPathComponent(name + "_tutti.png"))
        for i in r.allInstances {
            let one = try r.generateMaskedImage(ofInstances: IndexSet(integer: i), from: h, croppedToInstancesExtent: false)
            save(CIImage(cvPixelBuffer: one), outDir.appendingPathComponent(name + "_\(i).png"))
        }
        _ = src
    } catch { print(name, "errore:", error) }
}
