// make_icon.swift — renders MacRAMMap's app icon (1024×1024 PNG).
//
//   swift tools/make_icon.swift <output.png>
//
// Design: macOS squircle with a deep-blue gradient; a RAM module whose chip
// area is a "memory map" grid in the app's own memory-state colours
// (app = blue, wired = coral, compressed = amber, cache = teal, free = green).

import AppKit
import CoreGraphics

let size: CGFloat = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon_1024.png"

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { fatalError("no context") }

// ── Background squircle (Apple grid: 824 pt body inset 100 pt) ──────────────
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow under the tile
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(squircle)
ctx.setFillColor(rgb(20, 27, 60))
ctx.fillPath()
ctx.restoreGState()

// Gradient fill
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
let bg = CGGradient(colorsSpace: space,
                    colors: [rgb(14, 22, 52), rgb(30, 58, 138), rgb(14, 116, 178)] as CFArray,
                    locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])

// Soft top highlight
let glow = CGGradient(colorsSpace: space,
                      colors: [rgb(255, 255, 255, 0.16), rgb(255, 255, 255, 0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 900), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 900), endRadius: 560, options: [])
ctx.restoreGState()

// ── RAM module ───────────────────────────────────────────────────────────────
let module = CGRect(x: 196, y: 330, width: 632, height: 330)
let notchW: CGFloat = 34, notchH: CGFloat = 46
let notchX = module.minX + module.width * 0.62

// Module outline with a key notch cut into the bottom edge.
let modulePath = CGMutablePath()
let r: CGFloat = 26
modulePath.move(to: CGPoint(x: module.minX + r, y: module.minY))
modulePath.addLine(to: CGPoint(x: notchX, y: module.minY))
modulePath.addLine(to: CGPoint(x: notchX, y: module.minY + notchH))
modulePath.addArc(center: CGPoint(x: notchX + notchW / 2, y: module.minY + notchH),
                  radius: notchW / 2, startAngle: .pi, endAngle: 0, clockwise: true)
modulePath.addLine(to: CGPoint(x: notchX + notchW, y: module.minY))
modulePath.addLine(to: CGPoint(x: module.maxX - r, y: module.minY))
modulePath.addArc(tangent1End: CGPoint(x: module.maxX, y: module.minY),
                  tangent2End: CGPoint(x: module.maxX, y: module.maxY), radius: r)
modulePath.addArc(tangent1End: CGPoint(x: module.maxX, y: module.maxY),
                  tangent2End: CGPoint(x: module.minX, y: module.maxY), radius: r)
modulePath.addArc(tangent1End: CGPoint(x: module.minX, y: module.maxY),
                  tangent2End: CGPoint(x: module.minX, y: module.minY), radius: r)
modulePath.addArc(tangent1End: CGPoint(x: module.minX, y: module.minY),
                  tangent2End: CGPoint(x: module.maxX, y: module.minY), radius: r)
modulePath.closeSubpath()

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 30, color: rgb(0, 0, 0, 0.45))
ctx.addPath(modulePath)
ctx.setFillColor(rgb(16, 60, 52))
ctx.fillPath()
ctx.restoreGState()

// PCB gradient
ctx.saveGState()
ctx.addPath(modulePath)
ctx.clip()
let pcb = CGGradient(colorsSpace: space,
                     colors: [rgb(22, 92, 76), rgb(13, 58, 50)] as CFArray,
                     locations: [0, 1])!
ctx.drawLinearGradient(pcb, start: CGPoint(x: 0, y: module.maxY), end: CGPoint(x: 0, y: module.minY), options: [])

// Gold contacts along the bottom edge
let contactTop = module.minY + 58
var x = module.minX + 28
while x < module.maxX - 30 {
    if x + 14 < notchX - 6 || x > notchX + notchW + 6 {
        let pin = CGRect(x: x, y: module.minY - 2, width: 14, height: contactTop - module.minY)
        let gold = CGGradient(colorsSpace: space,
                              colors: [rgb(255, 214, 102), rgb(214, 158, 46)] as CFArray,
                              locations: [0, 1])!
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: pin, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(gold, start: CGPoint(x: 0, y: pin.maxY), end: CGPoint(x: 0, y: pin.minY), options: [])
        ctx.restoreGState()
    }
    x += 22
}
ctx.restoreGState()

// ── Memory-map grid (the "chips") ────────────────────────────────────────────
let palette: [CGColor] = [
    rgb(56, 140, 242),   // app memory — blue
    rgb(56, 140, 242),
    rgb(56, 140, 242),
    rgb(115, 184, 245),  // inactive — light blue
    rgb(230, 77, 71),    // wired — coral
    rgb(242, 158, 46),   // compressed — amber
    rgb(51, 191, 184),   // file cache — teal
    rgb(77, 199, 107),   // free — green
]
// Fixed pattern so the icon is deterministic (index into palette).
let pattern: [[Int]] = [
    [4, 4, 0, 0, 0, 1, 2, 3, 6, 6, 7, 7],
    [4, 0, 0, 1, 1, 2, 5, 5, 6, 6, 7, 7],
    [0, 0, 1, 2, 2, 5, 5, 3, 3, 6, 7, 7],
    [0, 1, 1, 2, 3, 3, 5, 6, 6, 6, 7, 7],
]
let grid = CGRect(x: module.minX + 34, y: contactTop + 30,
                  width: module.width - 68, height: module.maxY - contactTop - 64)
let cols = pattern[0].count, rows = pattern.count
let gap: CGFloat = 9
let cellW = (grid.width - gap * CGFloat(cols - 1)) / CGFloat(cols)
let cellH = (grid.height - gap * CGFloat(rows - 1)) / CGFloat(rows)

// Dark recessed backplate behind the grid
ctx.addPath(CGPath(roundedRect: grid.insetBy(dx: -12, dy: -12), cornerWidth: 16, cornerHeight: 16, transform: nil))
ctx.setFillColor(rgb(8, 22, 30, 0.85))
ctx.fillPath()

for row in 0..<rows {
    for col in 0..<cols {
        let cell = CGRect(
            x: grid.minX + CGFloat(col) * (cellW + gap),
            y: grid.maxY - CGFloat(row + 1) * cellH - CGFloat(row) * gap,
            width: cellW, height: cellH
        )
        let path = CGPath(roundedRect: cell, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(palette[pattern[row][col]])
        ctx.fillPath()
        // glossy top edge
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.setFillColor(rgb(255, 255, 255, 0.18))
        ctx.fill(CGRect(x: cell.minX, y: cell.maxY - cellH * 0.35, width: cell.width, height: cellH * 0.35))
        ctx.restoreGState()
    }
}

// ── Write PNG ────────────────────────────────────────────────────────────────
guard let image = ctx.makeImage() else { fatalError("no image") }
let rep = NSBitmapImageRep(cgImage: image)
guard let data = rep.representation(using: .png, properties: [:]) else { fatalError("png") }
try! data.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
