// Draws the app's icon: the Midnight mark in white on Midnight's blue (#0000FE), as the web wallet's favicon
// (`public/favicon.svg` of umbra-web-client). Writes the 1024 × 1024 opaque PNG of the asset catalog; iOS rounds its
// corners itself.
//
//   swift App/icon/make-icon.swift            (from the repository's root)

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let out = URL(fileURLWithPath: "App/UmbraWalletApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png")

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// Top-left origin, y down, as the mark's drawing.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 254 / 255, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

// The mark: a ring (outer radius 171.51, inner 139.88) and three squares of 32.2 stacked above the centre, on a
// 343.02 square, drawn 560 pixels wide in the middle.
let scale = 560.0 / 343.02
let origin = (Double(size) - 560) / 2
func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
    CGRect(x: origin + x * scale, y: origin + y * scale, width: w * scale, height: h * scale)
}
let mark = CGMutablePath()
mark.addEllipse(in: box(0, 0, 343.02, 343.02))
mark.addEllipse(in: box(31.63, 31.63, 279.76, 279.76))
for y in [155.41, 104.58, 53.75] { mark.addRect(box(155.41, y, 32.2, 32.2)) }
ctx.addPath(mark)
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
ctx.fillPath(using: .evenOdd)

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out.path)") }
print("wrote \(out.path)")
