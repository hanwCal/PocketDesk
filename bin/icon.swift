#!/usr/bin/env swift
// Run with `swift bin/icon.swift` from the PocketDesk directory.
import Foundation
import CoreGraphics
import ImageIO

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let catalog = root.appendingPathComponent("Phone/Assets.xcassets")
let appIcon = catalog.appendingPathComponent("AppIcon.appiconset")
let build = root.appendingPathComponent(".build")
let iconset = build.appendingPathComponent("PocketDesk.iconset")
let fm = FileManager.default
for dir in [appIcon, iconset] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
    let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: rgb + [a])!
}

typealias P = CGPoint
func point(_ x: CGFloat, _ y: CGFloat) -> P { P(x: x, y: y) }

// Circular fillets keep the perspective and the cursor distinct at Dock sizes.
func outline(_ anchors: [(CGFloat, CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    let vertices = anchors.map { point($0.0, $0.1) }
    let first = vertices.first!, last = vertices.last!
    path.move(to: point((first.x + last.x) / 2, (first.y + last.y) / 2))
    for (index, item) in anchors.enumerated() {
        path.addArc(tangent1End: vertices[index], tangent2End: vertices[(index + 1) % vertices.count], radius: item.2)
    }
    path.closeSubpath()
    return path
}

func draw(_ size: Int, mac: Bool, to url: URL) {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: alpha.rawValue)!
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    func paint(_ path: CGPath, _ colors: [Int], _ start: P, _ end: P) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let gradient = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
        c.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    func glow(_ center: P, _ radius: CGFloat, _ hex: Int, _ opacity: CGFloat) {
        let stops = [color(hex,opacity), color(hex,0)] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: stops, locations: nil)!
        c.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    if mac {
        c.translateBy(x: 96, y: 96)
        c.scaleBy(x: 832/1024, y: 832/1024)
        let shape = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024),
                           cornerWidth: 223, cornerHeight: 223, transform: nil)
        c.addPath(shape)
        c.clip()
    }
    let canvas = CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil)
    paint(canvas, [0x15434C, 0x0A202D, 0x071520], point(150,0), point(820,980))
    glow(point(270,185), 740, 0x3BE7CD, 0.19)
    glow(point(802,768), 510, 0x057B86, 0.28)

    let display = outline([(150,237,73), (790,145,73), (780,526,38), (199,610,38)])
    let deck = outline([(196,650,28), (794,563,28), (935,732,49), (251,838,49)])
    let pointer = outline([(364,303,17), (589,393,14), (502,414,8), (460,501,14)])
    let bar = outline([(440,734,13), (656,701,13), (677,733,13), (458,767,13)])

    func plate(_ shape: CGPath, colors: [Int], rim: [Int], from: P, to: P) {
        c.saveGState()
        c.translateBy(x: 0, y: 13)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -18), blur: 42, color: color(0x010812,0.44))
        c.setFillColor(color(0x0C3C46))
        c.addPath(shape)
        c.fillPath()
        c.restoreGState()
        paint(shape, rim, point(200,440), point(805,406))
        c.restoreGState()
        paint(shape, colors, from, to)
        c.saveGState()
        c.addPath(shape)
        c.clip()
        c.addPath(shape)
        c.setLineWidth(6)
        c.setStrokeColor(color(0xFFFFFF,0.45))
        c.strokePath()
        c.restoreGState()
    }

    plate(display, colors: [0xFFFFFF,0xEBFFFC,0xA2EEE7], rim: [0x8DDCD9,0x45A8B7,0x2A7588],
          from: point(321,208), to: point(520,577))
    paint(pointer, [0x0B2432,0x115366], point(419,316), point(496,497))
    plate(deck, colors: [0xB2FFF0,0x74EFDA,0x39CCCE], rim: [0x2D9D9D,0x107B89,0x0B5B72],
          from: point(283,607), to: point(544,819))
    paint(bar, [0x0B3B4A,0x0C5C68], point(516,713), point(525,764))

    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, c.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
}

draw(1024, mac: false, to: appIcon.appendingPathComponent("PocketDesk.png"))
let info = ["author":"xcode", "version":1] as [String:Any]
let image = ["filename":"PocketDesk.png", "idiom":"universal", "platform":"ios", "size":"1024x1024"]
func metadata(_ url: URL, _ data: [String:Any]) throws {
    try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted,.sortedKeys])
        .write(to: url.appendingPathComponent("Contents.json"))
}
try metadata(catalog, ["info":info])
try metadata(appIcon, ["info":info,"images":[image]])
for base in [16,32,128,256,512] {
    for scale in [1,2] {
        let suffix = scale == 1 ? "" : "@2x"
        draw(base * scale, mac: true, to: iconset.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c","icns",iconset.path,"-o",build.appendingPathComponent("PocketDesk.icns").path]
try tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
