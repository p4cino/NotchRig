#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IconGenerationError: Error, CustomStringConvertible {
  case usage(String)
  case graphicsInitFailed(Int)
  case destinationFailed(URL)
  case iconutilFailed(Int32)

  var description: String {
    switch self {
    case .usage(let msg):
      return msg
    case .graphicsInitFailed(let size):
      return "Failed to create CoreGraphics context or image for size \(size)"
    case .destinationFailed(let url):
      return "Failed to write PNG icon asset at \(url.path)"
    case .iconutilFailed(let status):
      return "iconutil exited with status \(status)"
    }
  }
}

private struct IconSpec {
  let filename: String
  let pixelSize: Int
}

private let iconSpecs: [IconSpec] = [
  IconSpec(filename: "icon_16x16.png", pixelSize: 16),
  IconSpec(filename: "icon_16x16@2x.png", pixelSize: 32),
  IconSpec(filename: "icon_32x32.png", pixelSize: 32),
  IconSpec(filename: "icon_32x32@2x.png", pixelSize: 64),
  IconSpec(filename: "icon_128x128.png", pixelSize: 128),
  IconSpec(filename: "icon_128x128@2x.png", pixelSize: 256),
  IconSpec(filename: "icon_256x256.png", pixelSize: 256),
  IconSpec(filename: "icon_256x256@2x.png", pixelSize: 512),
  IconSpec(filename: "icon_512x512.png", pixelSize: 512),
  IconSpec(filename: "icon_512x512@2x.png", pixelSize: 1024),
]

private func makeRoundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
  CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private func makeNotchCutoutPath(in bodyRect: CGRect) -> CGPath {
  let w = bodyRect.width
  let h = bodyRect.height
  let notchW = w * 0.42
  let notchH = h * 0.145
  let topY = bodyRect.maxY
  let bottomY = topY - notchH
  let leftX = bodyRect.midX - notchW / 2.0
  let rightX = bodyRect.midX + notchW / 2.0
  let shoulder = w * 0.045
  let cornerR = notchH * 0.48

  let path = CGMutablePath()
  path.move(to: CGPoint(x: leftX - shoulder, y: topY))
  path.addCurve(
    to: CGPoint(x: leftX, y: topY - cornerR * 0.75),
    control1: CGPoint(x: leftX - shoulder * 0.35, y: topY),
    control2: CGPoint(x: leftX, y: topY - cornerR * 0.20)
  )
  path.addLine(to: CGPoint(x: leftX, y: bottomY + cornerR))
  path.addQuadCurve(
    to: CGPoint(x: leftX + cornerR, y: bottomY),
    control: CGPoint(x: leftX, y: bottomY)
  )
  path.addLine(to: CGPoint(x: rightX - cornerR, y: bottomY))
  path.addQuadCurve(
    to: CGPoint(x: rightX, y: bottomY + cornerR),
    control: CGPoint(x: rightX, y: bottomY)
  )
  path.addLine(to: CGPoint(x: rightX, y: topY - cornerR * 0.75))
  path.addCurve(
    to: CGPoint(x: rightX + shoulder, y: topY),
    control1: CGPoint(x: rightX, y: topY - cornerR * 0.20),
    control2: CGPoint(x: rightX + shoulder * 0.35, y: topY)
  )
  path.closeSubpath()
  return path
}

private func renderIcon(pixelSize: Int) throws -> CGImage {
  guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    throw IconGenerationError.graphicsInitFailed(pixelSize)
  }

  let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
  guard
    let ctx = CGContext(
      data: nil,
      width: pixelSize,
      height: pixelSize,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: bitmapInfo
    )
  else {
    throw IconGenerationError.graphicsInitFailed(pixelSize)
  }

  let s = CGFloat(pixelSize)
  ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))
  ctx.setAllowsAntialiasing(true)
  ctx.setShouldAntialias(true)
  ctx.interpolationQuality = .high

  // Standard macOS icon canvas margin (~10% per side)
  let inset = s * 0.09765625
  let bodyRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
  let cornerRadius = bodyRect.width * 0.225
  let squirclePath = makeRoundedRectPath(bodyRect, radius: cornerRadius)

  // Subtle drop shadow
  ctx.saveGState()
  ctx.setShadow(
    offset: CGSize(width: 0, height: -s * 0.014),
    blur: s * 0.032,
    color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)
  )
  ctx.addPath(squirclePath)
  ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0))
  ctx.fillPath()
  ctx.restoreGState()

  // Clip to squircle body
  ctx.saveGState()
  ctx.addPath(squirclePath)
  ctx.clip()

  // Deep obsidian vertical background gradient
  let bgColors: [CGFloat] = [
    0.15, 0.17, 0.22, 1.0,
    0.09, 0.10, 0.13, 1.0,
    0.04, 0.045, 0.06, 1.0,
  ]
  let bgLocations: [CGFloat] = [0.0, 0.45, 1.0]
  if let bgGradient = CGGradient(
    colorSpace: colorSpace, colorComponents: bgColors, locations: bgLocations, count: 3)
  {
    ctx.drawLinearGradient(
      bgGradient,
      start: CGPoint(x: bodyRect.midX, y: bodyRect.maxY),
      end: CGPoint(x: bodyRect.midX, y: bodyRect.minY),
      options: []
    )
  }

  // Subtle radial ambient glow behind the notch
  let glowColors: [CGFloat] = [
    0.26, 0.56, 0.98, 0.30,
    0.14, 0.32, 0.72, 0.10,
    0.0, 0.0, 0.0, 0.0,
  ]
  let glowLocations: [CGFloat] = [0.0, 0.45, 1.0]
  if let glowGradient = CGGradient(
    colorSpace: colorSpace, colorComponents: glowColors, locations: glowLocations, count: 3)
  {
    let center = CGPoint(x: bodyRect.midX, y: bodyRect.maxY - bodyRect.height * 0.16)
    ctx.drawRadialGradient(
      glowGradient,
      startCenter: center,
      startRadius: 0,
      endCenter: center,
      endRadius: bodyRect.width * 0.56,
      options: []
    )
  }

  // Specular top highlight arc
  let highlightRect = CGRect(
    x: bodyRect.minX + bodyRect.width * 0.08,
    y: bodyRect.maxY - bodyRect.height * 0.16,
    width: bodyRect.width * 0.84,
    height: bodyRect.height * 0.16
  )
  let highlightColors: [CGFloat] = [
    1.0, 1.0, 1.0, 0.18,
    1.0, 1.0, 1.0, 0.0,
  ]
  if let highlightGradient = CGGradient(
    colorSpace: colorSpace, colorComponents: highlightColors, locations: [0.0, 1.0], count: 2)
  {
    ctx.saveGState()
    ctx.addPath(makeRoundedRectPath(highlightRect, radius: highlightRect.height * 0.5))
    ctx.clip()
    ctx.drawLinearGradient(
      highlightGradient,
      start: CGPoint(x: bodyRect.midX, y: bodyRect.maxY),
      end: CGPoint(x: bodyRect.midX, y: highlightRect.minY),
      options: []
    )
    ctx.restoreGState()
  }

  // Notch cutout silhouette at top edge
  let notchPath = makeNotchCutoutPath(in: bodyRect)
  ctx.addPath(notchPath)
  ctx.setFillColor(CGColor(srgbRed: 0.02, green: 0.022, blue: 0.028, alpha: 1.0))
  ctx.fillPath()

  // Crisp inner rim on the notch cutout
  ctx.saveGState()
  ctx.addPath(notchPath)
  ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
  ctx.setLineWidth(max(1.0, s * 0.004))
  ctx.strokePath()
  ctx.restoreGState()

  // Hub status indicator dots / pill inside the notch
  let pillW = bodyRect.width * 0.14
  let pillH = max(2.0, bodyRect.height * 0.026)
  let pillRect = CGRect(
    x: bodyRect.midX - pillW / 2.0,
    y: bodyRect.maxY - bodyRect.height * 0.088,
    width: pillW,
    height: pillH
  )
  ctx.addPath(makeRoundedRectPath(pillRect, radius: pillH / 2.0))
  ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.92))
  ctx.fillPath()

  // Subtle modular hub widget tiles below the notch
  let tileGap = bodyRect.width * 0.048
  let tileRowW = bodyRect.width * 0.68
  let smallTileW = (tileRowW - tileGap) / 2.0
  let smallTileH = bodyRect.height * 0.19
  let rowY = bodyRect.midY - bodyRect.height * 0.02
  let leftTileX = bodyRect.midX - tileRowW / 2.0

  for index in 0..<2 {
    let tileRect = CGRect(
      x: leftTileX + CGFloat(index) * (smallTileW + tileGap),
      y: rowY,
      width: smallTileW,
      height: smallTileH
    )
    let tilePath = makeRoundedRectPath(tileRect, radius: smallTileH * 0.28)
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.085))
    ctx.fillPath()
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    ctx.setLineWidth(max(0.75, s * 0.003))
    ctx.strokePath()
  }

  let wideTileRect = CGRect(
    x: leftTileX,
    y: rowY - tileGap - smallTileH * 0.88,
    width: tileRowW,
    height: smallTileH * 0.88
  )
  let wideTilePath = makeRoundedRectPath(wideTileRect, radius: wideTileRect.height * 0.30)
  ctx.addPath(wideTilePath)
  ctx.setFillColor(CGColor(srgbRed: 0.28, green: 0.58, blue: 0.98, alpha: 0.16))
  ctx.fillPath()
  ctx.addPath(wideTilePath)
  ctx.setStrokeColor(CGColor(srgbRed: 0.46, green: 0.74, blue: 1.0, alpha: 0.28))
  ctx.setLineWidth(max(0.75, s * 0.003))
  ctx.strokePath()

  ctx.restoreGState()

  // Outer squircle rim highlight
  ctx.addPath(squirclePath)
  ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16))
  ctx.setLineWidth(max(1.0, s * 0.005))
  ctx.strokePath()

  guard let image = ctx.makeImage() else {
    throw IconGenerationError.graphicsInitFailed(pixelSize)
  }
  return image
}

private func writePNG(_ image: CGImage, to url: URL) throws {
  guard
    let dest = CGImageDestinationCreateWithURL(
      url as CFURL,
      UTType.png.identifier as CFString,
      1,
      nil
    )
  else {
    throw IconGenerationError.destinationFailed(url)
  }
  CGImageDestinationAddImage(dest, image, nil)
  if !CGImageDestinationFinalize(dest) {
    throw IconGenerationError.destinationFailed(url)
  }
}

private func parseOutputPath(from args: [String]) throws -> URL {
  var output: String?
  var idx = 1
  while idx < args.count {
    let arg = args[idx]
    if arg == "--output" || arg == "-o" {
      guard idx + 1 < args.count else {
        throw IconGenerationError.usage("Usage: generate-icon.swift [--output] <output.icns>")
      }
      output = args[idx + 1]
      idx += 2
    } else if arg == "--help" || arg == "-h" {
      throw IconGenerationError.usage("Usage: generate-icon.swift [--output] <output.icns>")
    } else if arg.hasPrefix("-") {
      throw IconGenerationError.usage("Unknown flag: \(arg)")
    } else {
      output = arg
      idx += 1
    }
  }
  guard let path = output, !path.isEmpty else {
    throw IconGenerationError.usage("Usage: generate-icon.swift [--output] <output.icns>")
  }
  return URL(fileURLWithPath: path)
}

do {
  let outputURL = try parseOutputPath(from: CommandLine.arguments)
  let fm = FileManager.default
  try fm.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
  )

  let tempDir = fm.temporaryDirectory.appendingPathComponent(
    "notchhub-icon-\(UUID().uuidString)",
    isDirectory: true
  )
  let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
  try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
  defer {
    try? fm.removeItem(at: tempDir)
  }

  for spec in iconSpecs {
    let image = try renderIcon(pixelSize: spec.pixelSize)
    let fileURL = iconsetURL.appendingPathComponent(spec.filename)
    try writePNG(image, to: fileURL)
  }

  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
  process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
  try process.run()
  process.waitUntilExit()

  if process.terminationStatus != 0 {
    throw IconGenerationError.iconutilFailed(process.terminationStatus)
  }
} catch {
  fputs("error: \(error)\n", stderr)
  exit(1)
}
