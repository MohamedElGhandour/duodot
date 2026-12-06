// Wasl app icon ("Night link"): a dark rounded tile with a white dot (the phone)
// joined to a glowing green dot (the Mac). Drawn in code so every size comes from
// one source. build.sh compiles this, renders an .iconset and runs iconutil.
// Usage: AppIcon <output.iconset>
import SwiftUI

let green = Color(red: 0.13, green: 0.70, blue: 0.40)

struct Icon: View {
    /// Small renders (16/32 pt) are drawn already rounded: macOS 26 doesn't mask
    /// them and would show a square.
    var rounded = false
    var body: some View {
        ZStack {
            // Full-bleed square: macOS 26 masks it to its own rounded shape. An inset
            // tile with transparent margins gets a grey frame at small sizes instead.
            RoundedRectangle(cornerRadius: rounded ? 230 : 0, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.06)],
                                     startPoint: .top, endPoint: .bottom))
            HStack(spacing: 0) {
                Circle().fill(.white).frame(width: 186)
                Capsule().fill(green).frame(width: 270, height: 56)
                    .shadow(color: green.opacity(0.9), radius: 30)
                Circle().fill(green).frame(width: 186)
                    .shadow(color: green.opacity(0.9), radius: 40)
            }
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor func write(_ px: Int, _ name: String, into dir: URL) throws {
    let r = ImageRenderer(content: Icon(rounded: px <= 64))
    r.scale = CGFloat(px) / 1024
    guard let cg = r.cgImage,
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: dir.appendingPathComponent(name))
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try MainActor.assumeIsolated {
    for size in [16, 32, 128, 256, 512] {
        try write(size, "icon_\(size)x\(size).png", into: out)
        try write(size * 2, "icon_\(size)x\(size)@2x.png", into: out)
    }
}
