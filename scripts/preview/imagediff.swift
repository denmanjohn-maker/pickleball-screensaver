// Compares same-named PNGs in two directories and prints, per image, the share
// of pixels that differ by more than a rounding step and the largest channel
// difference. Informational: always exits 0 unless an image can't be read.
//
//   swiftc scripts/preview/imagediff.swift -o /tmp/imagediff
//   /tmp/imagediff <before-dir> <after-dir>
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    fputs("usage: imagediff <before-dir> <after-dir>\n", stderr)
    exit(2)
}

func pixels(_ url: URL) -> (width: Int, height: Int, bytes: [UInt8])? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? (w, h, bytes) : nil
}

let before = URL(fileURLWithPath: args[1], isDirectory: true)
let after = URL(fileURLWithPath: args[2], isDirectory: true)
let names = ((try? FileManager.default.contentsOfDirectory(atPath: before.path)) ?? [])
    .filter { $0.hasSuffix(".png") }.sorted()
print("image                       changed px   max delta   mean delta")
for name in names {
    let label = name.padding(toLength: 26, withPad: " ", startingAt: 0)
    guard let a = pixels(before.appendingPathComponent(name)) else {
        print("\(label)  unreadable before image"); continue
    }
    guard let b = pixels(after.appendingPathComponent(name)) else {
        print("\(label)  missing after image"); continue
    }
    guard a.width == b.width, a.height == b.height else {
        print("\(label)  size changed \(a.width)x\(a.height) -> \(b.width)x\(b.height)"); continue
    }
    var changed = 0, maxDelta = 0, total = 0
    for i in stride(from: 0, to: a.bytes.count, by: 4) {
        var pixelMax = 0
        for c in 0..<3 {
            let d = abs(Int(a.bytes[i + c]) - Int(b.bytes[i + c]))
            total += d
            pixelMax = max(pixelMax, d)
        }
        if pixelMax > 2 { changed += 1 }
        maxDelta = max(maxDelta, pixelMax)
    }
    let count = a.width * a.height
    print(label + String(format: "  %9.3f%%   %9d   %10.4f",
                         100 * Double(changed) / Double(count), maxDelta, Double(total) / Double(count * 3)))
}
