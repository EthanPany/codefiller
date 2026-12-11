// Turns the generated image into a clean 1024px macOS icon:
// finds the solid squircle, crops it, re-masks it with smooth corners on
// Apple's icon grid (824px body, 100px margin) and adds a soft shadow.
import AppKit

let args = CommandLine.arguments
let src = NSImage(contentsOfFile: args[1])!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let w = src.width, h = src.height
let ctx0 = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx0.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
let px = ctx0.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)

// Solid body = rows/columns where most pixels are opaque.
func opaque(_ x: Int, _ y: Int) -> Bool { px[(y * w + x) * 4 + 3] > 250 }
let mid = h / 2, midX = w / 2
var minX = 0, maxX = w - 1, minY = 0, maxY = h - 1
while minX < w && !opaque(minX, mid) { minX += 1 }
while maxX > 0 && !opaque(maxX, mid) { maxX -= 1 }
while minY < h && !opaque(midX, minY) { minY += 1 }
while maxY > 0 && !opaque(midX, maxY) { maxY -= 1 }
// Colors of the gradient, sampled inside the body (top-down pixel coords).
func color(_ x: Int, _ y: Int) -> CGColor {
    let i = (y * w + x) * 4
    return CGColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
}
let bw = maxX - minX, bh = maxY - minY
let topRight = color(minX + bw * 85 / 100, minY + bh * 12 / 100)
let bottomLeft = color(minX + bw * 12 / 100, minY + bh * 88 / 100)
print("body bbox x \(minX)-\(maxX) y \(minY)-\(maxY)")

// Glyph layer: only the white key and dots, as white with alpha by brightness.
let glyph = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let g = glyph.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
for y in minY...maxY {
    for x in minX...maxX {
        let i = (y * w + x) * 4
        let lo = Int(min(px[i], px[i + 1], px[i + 2]))   // white has a high minimum channel
        let a = UInt8(max(0, min(255, (lo - 120) * 255 / 110)))
        g[i] = a; g[i + 1] = a; g[i + 2] = a; g[i + 3] = a
    }
}
let glyphImg = glyph.makeImage()!.cropping(to: CGRect(x: minX, y: minY, width: bw, height: bh))!

let size = 1024, body: CGFloat = 824, margin: CGFloat = 100
let out = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let rect = CGRect(x: margin, y: margin + 8, width: body, height: body)
let path = CGPath(roundedRect: rect, cornerWidth: body * 0.225, cornerHeight: body * 0.225, transform: nil)

out.saveGState()
out.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.3))
out.addPath(path); out.setFillColor(bottomLeft); out.fillPath()
out.restoreGState()

out.saveGState()
out.addPath(path); out.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [bottomLeft, topRight] as CFArray, locations: [0, 1])!
out.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
out.interpolationQuality = .high
// cropping() works in top-down image space, so the glyph lands upright.
out.draw(glyphImg, in: rect)
out.restoreGState()

let rep = NSBitmapImageRep(cgImage: out.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
