// Draws DonDep's app icon (original artwork) and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// The hero card's ring ("how much is clean") around a white sparkle, centred on the app's blue gradient squircle.
import AppKit
import SwiftUI

private func hex(_ value: UInt32) -> Color {
    Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
}

/// A four-pointed star with concave sides.
private struct Sparkle: Shape {
    var pinch: CGFloat = 0.18

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        let tips = [CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x + r, y: c.y), CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x - r, y: c.y)]
        var path = Path()
        path.move(to: tips[0])
        for index in 0 ..< 4 {
            let next = tips[(index + 1) % 4]
            path.addQuadCurve(to: next, control: CGPoint(x: c.x + (tips[index].x - c.x + next.x - c.x) * pinch,
                                                         y: c.y + (tips[index].y - c.y + next.y - c.y) * pinch))
        }
        path.closeSubpath()
        return path
    }
}

private struct AppIcon: View {
    let side: CGFloat = 1024
    /// Apple's macOS grid: an 824 pt body centred on the 1024 canvas.
    let body824: CGFloat = 824

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: body824 * 0.2237, style: .continuous)
        ZStack {
            ZStack {
                // The hero card's gradient: light periwinkle to deep blue.
                LinearGradient(colors: [hex(0xA9C5F6), hex(0x7096E0), hex(0x4C73C8)], startPoint: .topLeading, endPoint: .bottomTrailing)
                // A soft light on the top half, as on the app's glass.
                LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0)], startPoint: .top, endPoint: .center)

                // A ring three-quarters full around a sparkle, both white and centred.
                ZStack {
                    Circle().stroke(.white.opacity(0.28), lineWidth: 58).frame(width: 520, height: 520)
                    Circle()
                        .trim(from: 0, to: 0.72)
                        .stroke(.white, style: StrokeStyle(lineWidth: 58, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 520, height: 520)
                    Sparkle(pinch: 0.16).fill(.white).frame(width: 250, height: 250)
                }
                .shadow(color: hex(0x2A4D9B).opacity(0.25), radius: 18, y: 10)
            }
            .frame(width: body824, height: body824)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom),
                                   lineWidth: 4)
            }
            .shadow(color: hex(0x2A4D9B).opacity(0.3), radius: 26, y: 16)
        }
        .frame(width: side, height: side)
    }
}

@MainActor
func render() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
    let renderer = ImageRenderer(content: AppIcon())
    renderer.scale = 1
    guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    let master = root.appending(path: "Resources/AppIcon-1024.png")
    try png.write(to: master)

    let iconset = FileManager.default.temporaryDirectory.appending(path: "AppIcon.iconset")
    try? FileManager.default.removeItem(at: iconset)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
            let sips = Process()
            sips.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
            sips.arguments = ["-z", "\(pixels)", "\(pixels)", master.path, "--out", iconset.appending(path: name).path]
            sips.standardOutput = FileHandle.nullDevice
            try sips.run()
            sips.waitUntilExit()
        }
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appending(path: "Resources/AppIcon.icns").path]
    try iconutil.run()
    iconutil.waitUntilExit()
    print(iconutil.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
}

try MainActor.assumeIsolated { try render() }
