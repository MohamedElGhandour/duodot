// Gallery: the phone's photos (DCIM and Pictures) as a grid of thumbnails, newest first.
// Thumbnails come from the small preview cameras embed in each JPEG: only the first 128 KB
// of a photo crosses the cable. Files without one (PNG screenshots, WebP) are pulled whole.
import SwiftUI
import ImageIO
import CoreImage

let photoExtensions = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif"]
let videoExtensions = ["mp4", "mov", "3gp", "mkv", "webm"]
func isVideo(_ name: String) -> Bool { videoExtensions.contains((name as NSString).pathExtension.lowercased()) }

/// Every photo under DCIM and Pictures, newest first. Hidden folders (.thumbnails, .trash) are skipped.
func listPhotos(_ serial: String) -> [PhoneFile]? {
    let names = (photoExtensions + videoExtensions).map { "-iname '*.\($0)'" }.joined(separator: " -o ")
    let (ok, out) = adbOK(["-s", serial, "shell",
                           "find \(phoneRoot)/DCIM \(phoneRoot)/Pictures -type f ! -path '*/.*' \\( \(names) \\) -printf '%T@\\t%s\\t%p\\n'"])
    guard ok || !out.isEmpty else { return nil }  // find exits 1 when one of the two folders is missing
    return out.split(separator: "\n").compactMap { line -> PhoneFile? in
        let c = line.split(separator: "\t", maxSplits: 2)
        guard c.count == 3, c[2].hasPrefix("/") else { return nil }
        let path = String(c[2])
        return PhoneFile(name: (path as NSString).lastPathComponent, isDir: false, size: Int64(c[1]) ?? 0,
                         modified: Date(timeIntervalSince1970: Double(c[0]) ?? 0), remote: path)
    }
    .sorted { $0.modified > $1.modified }
}

/// Raw bytes from adb's stdout (exec-out keeps binary data intact).
func adbData(_ args: [String]) -> Data {
    guard let adbPath else { return Data() }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adbPath)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return Data() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return data
}

private let thumbCache = NSCache<NSString, NSImage>()
private let thumbQueue = DispatchQueue(label: "wasl.thumbs", attributes: .concurrent)
private let thumbSlots = DispatchSemaphore(value: 4)  // ponytail: 4 adb calls at once; raise if the cable has room

func thumbnail(_ serial: String, _ path: String) async -> NSImage? {
    if let hit = thumbCache.object(forKey: path as NSString) { return hit }
    return await withCheckedContinuation { done in
        thumbQueue.async {
            thumbSlots.wait()
            defer { thumbSlots.signal() }
            let size = [kCGImageSourceThumbnailMaxPixelSize: 360, kCGImageSourceCreateThumbnailWithTransform: true] as [CFString: Any]
            func make(_ data: Data, embeddedOnly: Bool) -> NSImage? {
                guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                var opts = size
                if embeddedOnly { opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = false }
                else { opts[kCGImageSourceCreateThumbnailFromImageAlways] = true }
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }
            let quoted = shellQuote(path), headSize = 131072
            let head = adbData(["-s", serial, "exec-out", "head -c \(headSize) \(quoted)"])
            let whole = head.count < headSize
            let image = (whole ? nil : embeddedPreview(head)).map { NSImage(cgImage: $0, size: .zero) }
                ?? make(whole ? head : adbData(["-s", serial, "exec-out", "cat \(quoted)"]), embeddedOnly: false)
            if let image { thumbCache.setObject(image, forKey: path as NSString) }
            done.resume(returning: image)
        }
    }
}

/// The small JPEG cameras tuck inside the EXIF block, cut out by hand and turned upright.
/// ImageIO won't use it from a cut-off file (it draws the half-loaded main image, grey at the bottom).
func embeddedPreview(_ head: Data) -> CGImage? {
    guard let start = head.dropFirst(2).range(of: Data([0xFF, 0xD8, 0xFF]))?.lowerBound,
          let end = head[start...].range(of: Data([0xFF, 0xD9]))?.upperBound,
          let src = CGImageSourceCreateWithData(head[start..<end] as CFData, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let props = CGImageSourceCreateWithData(head as CFData, nil)
        .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
    let turn = (props?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
    let ci = CIImage(cgImage: cg).oriented(turn)
    return CIContext().createCGImage(ci, from: ci.extent)
}

struct PhotoGrid: View {
    @ObservedObject var model: FilesModel
    @State private var selection: String?

    // Photos grouped by month, newest month first.
    private var months: [(String, [PhoneFile])] {
        let f = DateFormatter()
        f.dateFormat = "LLLL yyyy"
        var out: [(String, [PhoneFile])] = []
        for p in model.photos {
            let m = f.string(from: p.modified)
            if out.last?.0 == m { out[out.count - 1].1.append(p) } else { out.append((m, [p])) }
        }
        return out
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.s4)], alignment: .leading,
                      spacing: Space.s4, pinnedViews: []) {
                ForEach(months, id: \.0) { month, photos in
                    Section {
                        ForEach(photos) { cell($0) }
                    } header: {
                        Text(month).font(.text(TextSize.subhead, .semibold))
                            .padding(.top, Space.s16).padding(.bottom, Space.s4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, Space.s24).padding(.bottom, Space.s24)
            if model.photos.isEmpty && !model.loading {
                Text("No photos or videos in DCIM or Pictures").font(.text(TextSize.body))
                    .foregroundStyle(Palette.textTertiary).padding(Space.s48)
            }
        }
    }

    private func cell(_ f: PhoneFile) -> some View {
        Thumb(serial: model.serial ?? "", path: f.remote ?? "")
            .overlay {
                if selection == f.id {
                    RoundedRectangle(cornerRadius: Radius.md).stroke(Palette.accent, lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { open(f) }
            .onTapGesture { selection = f.id }
            .onDrag { phoneDrag(f, model) }
            .contextMenu {
                Button("Open") { open(f) }
                Button("Save to Downloads") { save(f) }
            }
            .accessibilityElement()
            .accessibilityLabel("\(f.name), \(f.modified.formatted(date: .abbreviated, time: .shortened))")
            .accessibilityAddTraits(.isImage)
            .accessibilityAction(named: "Open") { open(f) }
            .accessibilityAction(named: "Save to Downloads") { save(f) }
    }

    private func open(_ f: PhoneFile) { model.show(f) }

    private func save(_ f: PhoneFile) {
        model.pull(f, to: downloads) { if let url = $0 { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    }
}

/// One square thumbnail; loads when it scrolls into view.
struct Thumb: View {
    let serial: String
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Palette.fill
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill() }
            }
            .overlay {
                // ponytail: videos get a play mark, no frame; their index sits at the file's end, so a frame means pulling the whole video
                if isVideo(path) {
                    Image(systemName: "play.circle.fill").font(.system(size: Hero.stateGlyph))
                        .foregroundStyle(Palette.background, Palette.scrim)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .task(id: path) { if !isVideo(path) { image = await thumbnail(serial, path) } }
    }
}
