// Renders the StorageBar app icon (1024×1024 PNG): a donut of colored storage slices around a drive.
// Usage: swift tools/make-icon.swift out.png
import AppKit
import SwiftUI

struct Icon: View {
    // Same palette as the panel's categories.
    let slices: [(Color, Double)] = [
        (.purple, 0.20), (.orange, 0.15), (.blue, 0.14), (.mint, 0.11), (.pink, 0.08), (.yellow, 0.07),
    ]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.17, green: 0.15, blue: 0.32), Color(red: 0.05, green: 0.05, blue: 0.10)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: 185, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0.03)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 3)
                )
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 10)

            // Track for the free part of the disk.
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 96)
                .frame(width: 560, height: 560)

            // Used slices, with small gaps between them.
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                Circle()
                    .trim(from: seg.start + 0.006, to: seg.end - 0.006)
                    .stroke(seg.color.gradient, style: StrokeStyle(lineWidth: 96, lineCap: .butt))
                    .frame(width: 560, height: 560)
                    .rotationEffect(.degrees(-90))
            }

            Image(systemName: "internaldrive.fill")
                .font(.system(size: 190, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
        }
        .frame(width: 1024, height: 1024)
    }

    var segments: [(color: Color, start: Double, end: Double)] {
        var at = 0.0
        return slices.map { color, share in
            defer { at += share }
            return (color, at, at + share)
        }
    }
}

MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Icon())
    renderer.scale = 1
    guard let img = renderer.nsImage, let tiff = img.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { exit(1) }
    try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
