#!/usr/bin/env swift

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let canvasSize = 1024

/// 将十六进制颜色转换为 AppKit 颜色。
private func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// 绘制极简运动相机图标并输出无透明通道的 PNG。
private func generateIcon(at outputURL: URL) throws {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let bitmapContext = CGContext(
              data: nil,
              width: canvasSize,
              height: canvasSize,
              bitsPerComponent: 8,
              bytesPerRow: canvasSize * 4,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          ) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let context = NSGraphicsContext(cgContext: bitmapContext, flipped: false)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.shouldAntialias = true

    let canvas = NSRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
    color(0x07151F).setFill()
    canvas.fill()

    let background = NSGradient(colors: [color(0x07151F), color(0x103747)])!
    background.draw(in: canvas, angle: -45)

    let glowPath = NSBezierPath(ovalIn: NSRect(x: 136, y: 148, width: 752, height: 752))
    let glow = NSGradient(colorsAndLocations:
        (color(0x5DD9C8, alpha: 0.12), 0),
        (color(0x5DD9C8, alpha: 0), 1)
    )!
    glow.draw(in: glowPath, relativeCenterPosition: .zero)

    let body = NSBezierPath(
        roundedRect: NSRect(x: 200, y: 287, width: 624, height: 430),
        xRadius: 132,
        yRadius: 132
    )
    let bodyShadow = NSShadow()
    bodyShadow.shadowColor = color(0x02080C, alpha: 0.32)
    bodyShadow.shadowBlurRadius = 36
    bodyShadow.shadowOffset = NSSize(width: 0, height: -18)
    bodyShadow.set()
    color(0xF4F8F6).setFill()
    body.fill()

    NSGraphicsContext.current?.saveGraphicsState()
    NSShadow().set()

    let shutter = NSBezierPath(
        roundedRect: NSRect(x: 294, y: 704, width: 176, height: 62),
        xRadius: 31,
        yRadius: 31
    )
    color(0x5DD9C8).setFill()
    shutter.fill()

    color(0x0A202A).setFill()
    NSBezierPath(ovalIn: NSRect(x: 276, y: 345, width: 316, height: 316)).fill()

    color(0x5DD9C8).setFill()
    NSBezierPath(ovalIn: NSRect(x: 319, y: 388, width: 230, height: 230)).fill()

    color(0x0A202A).setFill()
    NSBezierPath(ovalIn: NSRect(x: 373, y: 442, width: 122, height: 122)).fill()

    color(0x5DD9C8).setFill()
    NSBezierPath(ovalIn: NSRect(x: 670, y: 523, width: 58, height: 58)).fill()

    NSGraphicsContext.current?.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()

    guard let image = bitmapContext.makeImage(),
          let destination = CGImageDestinationCreateWithURL(
              outputURL as CFURL,
              UTType.png.identifier as CFString,
              1,
              nil
          ) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw CocoaError(.fileWriteUnknown)
    }
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("用法：generate_app_icon.swift <输出路径>\n".utf8))
    exit(2)
}

do {
    try generateIcon(at: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    FileHandle.standardError.write(Data("图标生成失败：\(error.localizedDescription)\n".utf8))
    exit(1)
}
