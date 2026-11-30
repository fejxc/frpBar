#!/usr/bin/env swift
//
// make-icon.swift — 生成 frpBar 的应用图标（iconset），无需 Xcode。
//
// 用法:  swift scripts/make-icon.swift [输出目录]        默认输出目录: build
// 产物:  <输出目录>/icon.iconset/icon_*.png（10 个尺寸）
//        随后由 build.sh 调用 `iconutil -c icns` 转成 AppIcon.icns
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO

// MARK: - 参数与输出位置

let arguments = CommandLine.arguments
let outputDirectory = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "build", isDirectory: true)
    .standardizedFileURL
let iconsetDirectory = outputDirectory.appendingPathComponent("icon.iconset", isDirectory: true)

let iconEntries: [(fileName: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: error: \(message)\n".utf8))
    exit(1)
}

do {
    try FileManager.default.createDirectory(at: iconsetDirectory, withIntermediateDirectories: true)
} catch {
    fail("cannot create \(iconsetDirectory.path): \(error)")
}

// MARK: - 几何

/// macOS 风格的"连续圆角"方块。每个角用一段三次贝塞尔曲线：曲线起点沿边缘外延 1.28r，
/// 对角点落在半径为 r 的内切圆上，因此 r 就是 22.5% 的视觉圆角，而边缘与圆角之间过渡更平滑。
func roundedSquarePath(in rect: CGRect, cornerRadius radius: CGFloat) -> CGPath {
    let startOffset = radius * 1.28
    let controlOffset = radius * 0.354
    let minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
    let path = CGMutablePath()
    path.move(to: CGPoint(x: minX + startOffset, y: maxY))
    path.addLine(to: CGPoint(x: maxX - startOffset, y: maxY))
    path.addCurve(to: CGPoint(x: maxX, y: maxY - startOffset),
                  control1: CGPoint(x: maxX - controlOffset, y: maxY),
                  control2: CGPoint(x: maxX, y: maxY - controlOffset))
    path.addLine(to: CGPoint(x: maxX, y: minY + startOffset))
    path.addCurve(to: CGPoint(x: maxX - startOffset, y: minY),
                  control1: CGPoint(x: maxX, y: minY + controlOffset),
                  control2: CGPoint(x: maxX - controlOffset, y: minY))
    path.addLine(to: CGPoint(x: minX + startOffset, y: minY))
    path.addCurve(to: CGPoint(x: minX, y: minY + startOffset),
                  control1: CGPoint(x: minX + controlOffset, y: minY),
                  control2: CGPoint(x: minX, y: minY + controlOffset))
    path.addLine(to: CGPoint(x: minX, y: maxY - startOffset))
    path.addCurve(to: CGPoint(x: minX + startOffset, y: maxY),
                  control1: CGPoint(x: minX, y: maxY - controlOffset),
                  control2: CGPoint(x: minX + controlOffset, y: maxY))
    path.closeSubpath()
    return path
}

func srgbColor(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func makeContext(width: Int, height: Int) -> CGContext? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                     space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
}

// MARK: - SF Symbol

/// 把 SF Symbol 渲染成纯白位图。先按原样画进离屏上下文，再用 sourceIn 混合填白，
/// 这样不依赖 SymbolConfiguration 的着色行为，结果始终是白色。
func whiteSymbolImage(named name: String, pointSize: CGFloat) -> CGImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
    let symbol = base.withSymbolConfiguration(configuration) ?? base
    let size = symbol.size
    guard size.width >= 1, size.height >= 1,
          let context = makeContext(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
    else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    symbol.draw(in: CGRect(x: 0, y: 0, width: size.width, height: size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()

    context.setBlendMode(.sourceIn)
    context.setFillColor(srgbColor(1, 1, 1))
    context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    return context.makeImage()
}

/// 返回一个能放进 targetSide 正方形内的白色 SF Symbol；两个候选都不可用时返回 nil。
func symbolFittingSquare(side targetSide: CGFloat) -> CGImage? {
    for name in ["network", "arrow.left.arrow.right"] {
        // 先用 100pt 量出符号的自然尺寸，再按比例换算出刚好填满目标框的 pointSize。
        guard let probe = whiteSymbolImage(named: name, pointSize: 100),
              probe.width > 0, probe.height > 0 else { continue }
        let scale = targetSide / CGFloat(max(probe.width, probe.height))
        return whiteSymbolImage(named: name, pointSize: 100 * scale)
    }
    return nil
}

/// SF Symbol 完全不可用时的兜底：手绘一个"网络"图形（左上主节点连到右下两个子节点）。
func drawFallbackNetworkGlyph(in context: CGContext, center: CGPoint, side: CGFloat) {
    let nodeRadius = side * 0.13
    let main = CGPoint(x: center.x - side * 0.28, y: center.y + side * 0.26)
    let nodes = [CGPoint(x: center.x + side * 0.30, y: center.y + side * 0.04),
                 CGPoint(x: center.x - side * 0.04, y: center.y - side * 0.30)]
    context.setStrokeColor(srgbColor(1, 1, 1))
    context.setLineWidth(side * 0.09)
    context.setLineCap(.round)
    for node in nodes {
        context.move(to: main)
        context.addLine(to: node)
    }
    context.strokePath()
    context.setFillColor(srgbColor(1, 1, 1))
    for point in [main] + nodes {
        context.fillEllipse(in: CGRect(x: point.x - nodeRadius, y: point.y - nodeRadius,
                                       width: nodeRadius * 2, height: nodeRadius * 2))
    }
}

// MARK: - 绘制

/// 以 pixels × pixels 直接绘制图标（每个尺寸单独绘制，小尺寸更清晰）。
func drawIcon(pixels: Int) -> CGImage {
    let canvas = CGFloat(pixels)
    guard let context = makeContext(width: pixels, height: pixels) else { fail("cannot create \(pixels)px bitmap context") }
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // macOS 图标惯例：图形约占画布 80%，四周留透明边距。
    let side = canvas * 0.80
    let shape = CGRect(x: (canvas - side) / 2, y: (canvas - side) / 2, width: side, height: side)

    context.saveGState()
    context.addPath(roundedSquarePath(in: shape, cornerRadius: side * 0.225))
    context.clip()

    // 背景：蓝色 → 靛蓝 的垂直渐变。
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [
        srgbColor(0.25, 0.56, 0.98),
        srgbColor(0.31, 0.30, 0.92),
    ] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient,
                               start: CGPoint(x: shape.midX, y: shape.maxY),
                               end: CGPoint(x: shape.midX, y: shape.minY), options: [])
    // 顶部一层很淡的高光，增加一点体积感。
    let highlight = CGGradient(colorsSpace: colorSpace, colors: [
        srgbColor(1, 1, 1, alpha: 0.22),
        srgbColor(1, 1, 1, alpha: 0),
    ] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(highlight,
                               start: CGPoint(x: shape.midX, y: shape.maxY),
                               end: CGPoint(x: shape.midX, y: shape.midY), options: [])

    // 中央白色符号：稍微向左上偏移，给右下角的徽标留出空间。
    let glyphSide = side * 0.46
    let glyphCenter = CGPoint(x: shape.midX - side * 0.015, y: shape.midY + side * 0.025)
    if let symbol = symbolFittingSquare(side: glyphSide) {
        let symbolRect = CGRect(x: glyphCenter.x - CGFloat(symbol.width) / 2,
                                y: glyphCenter.y - CGFloat(symbol.height) / 2,
                                width: CGFloat(symbol.width), height: CGFloat(symbol.height))
        context.draw(symbol, in: symbolRect)
    } else {
        drawFallbackNetworkGlyph(in: context, center: glyphCenter, side: glyphSide)
    }

    // 右下角绿色圆形徽标，带一圈白色描边与背景分隔。渐变必须裁剪到徽标圆内，
    // 否则 drawRadialGradient 会一直涂到 endRadius。
    let badgeRadius = side * 0.085
    let ringWidth = side * 0.03
    let badgeCenter = CGPoint(x: shape.maxX - side * 0.19, y: shape.minY + side * 0.19)
    let outerRadius = badgeRadius + ringWidth
    context.setFillColor(srgbColor(1, 1, 1))
    context.fillEllipse(in: CGRect(x: badgeCenter.x - outerRadius, y: badgeCenter.y - outerRadius,
                                   width: outerRadius * 2, height: outerRadius * 2))
    context.saveGState()
    context.addEllipse(in: CGRect(x: badgeCenter.x - badgeRadius, y: badgeCenter.y - badgeRadius,
                                  width: badgeRadius * 2, height: badgeRadius * 2))
    context.clip()
    let badgeGradient = CGGradient(colorsSpace: colorSpace, colors: [
        srgbColor(0.36, 0.85, 0.52),
        srgbColor(0.13, 0.66, 0.36),
    ] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(badgeGradient,
                               startCenter: CGPoint(x: badgeCenter.x - badgeRadius * 0.3, y: badgeCenter.y + badgeRadius * 0.3),
                               startRadius: 0,
                               endCenter: badgeCenter, endRadius: badgeRadius * 1.2, options: [])
    context.restoreGState()
    context.restoreGState()

    guard let image = context.makeImage() else { fail("cannot render \(pixels)px icon") }
    return image
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fail("cannot create \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot write \(url.path)") }
}

// MARK: - 主流程

for entry in iconEntries {
    let url = iconsetDirectory.appendingPathComponent(entry.fileName)
    let image = drawIcon(pixels: entry.pixels)
    writePNG(image, to: url)
    print("make-icon: \(entry.fileName)  \(image.width)x\(image.height)")
}
print("make-icon: iconset written to \(iconsetDirectory.path)")
