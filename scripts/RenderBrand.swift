// Renders the app icon set and brand images from the same SwiftUI code the app uses.
// Usage: scripts/render-brand.sh
import AppKit
import SwiftUI

@main
struct RenderBrand {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fatalError("usage: RenderBrand <appiconset-dir> <brand-dir>") }
        let iconDir = URL(fileURLWithPath: args[1]), brandDir = URL(fileURLWithPath: args[2])

        // macOS icon grid: 1024 canvas, 824 artwork, soft drop shadow.
        let icon = ZStack {
            LogoMark(mood: .happy)
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 18, y: 12)
        }
        .frame(width: 1024, height: 1024)
        .environment(\.colorScheme, .light)

        let sizes: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
        var images: [[String: String]] = []
        for (pt, scale) in sizes {
            let px = pt * scale
            let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
            try render(icon, scale: CGFloat(px) / 1024, to: iconDir.appendingPathComponent(name))
            images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
        }
        let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
        try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
            .write(to: iconDir.appendingPathComponent("Contents.json"))

        // README / docs brand images
        let lockup = HStack(spacing: 28) {
            LogoMark(mood: .happy).frame(width: 180, height: 180)
            VStack(alignment: .leading, spacing: 6) {
                Text("NEUROVA").font(.system(size: 76, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [Palette.primary, Palette.sky], startPoint: .leading, endPoint: .trailing))
                Text("Your personal learning system").font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(40)
        .environment(\.colorScheme, .light)
        try render(lockup, scale: 1, to: brandDir.appendingPathComponent("neurova-lockup.png"))

        let moods = HStack(spacing: 40) {
            ForEach([MascotView.Mood.idle, .happy, .thinking, .sleepy], id: \.self) { mood in
                MascotView(mood: mood, animated: false).frame(width: 200, height: 200)
            }
        }
        .padding(30)
        .environment(\.colorScheme, .light)
        try render(moods, scale: 1, to: brandDir.appendingPathComponent("cortana-moods.png"))
    }

    @MainActor
    static func render(_ view: some View, scale: CGFloat, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let cg = renderer.cgImage else { fatalError("render failed: \(url.lastPathComponent)") }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png failed") }
        try png.write(to: url)
    }
}
