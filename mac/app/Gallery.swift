// Gallery: the phone's photos (DCIM and Pictures) as a grid of thumbnails, newest first.
// Thumbnails come from the small preview cameras embed in each JPEG: only the first 128 KB
// of a photo crosses the cable. Files without one (PNG screenshots, WebP) are pulled whole.
import SwiftUI
import ImageIO
import CoreImage
import CryptoKit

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
private let thumbOps: OperationQueue = {
    let q = OperationQueue()
    q.maxConcurrentOperationCount = 4  // ponytail: 4 adb calls at once; raise if the cable has room
    q.qualityOfService = .userInitiated
    return q
}()
private let thumbDir: URL = {
    let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("app.duodot/thumbs")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()
private final class Box { var image: NSImage? }

/// Same photo, same size and date: same thumbnail. A changed file gets a new key.
private func thumbKey(_ f: PhoneFile) -> String {
    Insecure.MD5.hash(data: Data("\(f.id)|\(f.size)|\(f.modified.timeIntervalSince1970)".utf8))
        .map { String(format: "%02x", $0) }.joined()
}

/// Memory, then disk, then the phone, at most 4 at a time and never on the main thread.
/// Cancelling the calling task (its cell scrolled away) drops the fetch before it reaches adb.
func thumbnail(_ serial: String, _ f: PhoneFile, priority: Operation.QueuePriority = .normal) async -> NSImage? {
    let key = thumbKey(f)
    if let hit = thumbCache.object(forKey: key as NSString) { return hit }
    if let disk = await savedThumbnail(f) { return disk }
    let op = BlockOperation(), box = Box()
    op.queuePriority = priority
    op.addExecutionBlock { [unowned op] in
        if !op.isCancelled { box.image = loadThumb(serial, f.remote ?? "", key) }
    }
    return await withTaskCancellationHandler {
        await withCheckedContinuation { done in
            op.completionBlock = { done.resume(returning: box.image) }
            thumbOps.addOperation(op)
        }
    } onCancel: { op.cancel() }
}

/// Files locked: drop every thumbnail held in memory.
func forgetThumbnails() { thumbCache.removeAllObjects() }

/// Already in memory: shown on the tile's first frame, no grey square, no fade.
func memoryThumbnail(_ f: PhoneFile) -> NSImage? { thumbCache.object(forKey: thumbKey(f) as NSString) }

/// Saved on the Mac: read and decoded off the main thread, never queued behind phone fetches.
func savedThumbnail(_ f: PhoneFile) async -> NSImage? {
    let key = thumbKey(f)
    return await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async {
            let url = thumbDir.appendingPathComponent(key + ".jpg")
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return done.resume(returning: nil) }
            let image = NSImage(cgImage: cg, size: .zero)
            thumbCache.setObject(image, forKey: key as NSString)
            done.resume(returning: image)
        }
    }
}

private func loadThumb(_ serial: String, _ path: String, _ key: String) -> NSImage? {
    let file = thumbDir.appendingPathComponent(key + ".jpg")
    if isVideo(path) {  // Android already keeps a small frame of every video; ask for that
        guard let id = videoID(serial, path),
              let cg = downsample(adbData(["-s", serial, "exec-out", "content read --uri content://media/external/video/media/\(id)/thumbnail"]))
        else { return nil }
        return keep(cg, key, file)
    }
    let quoted = shellQuote(path), headSize = 131072
    let head = adbData(["-s", serial, "exec-out", "head -c \(headSize) \(quoted)"])
    let whole = head.count < headSize
    guard let cg = (whole ? nil : embeddedPreview(head))
            ?? downsample(whole ? head : adbData(["-s", serial, "exec-out", "cat \(quoted)"])) else { return nil }
    return keep(cg, key, file)
}

private func keep(_ cg: CGImage, _ key: String, _ file: URL) -> NSImage {
    let image = NSImage(cgImage: cg, size: .zero)
    thumbCache.setObject(image, forKey: key as NSString)
    try? NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: file)
    return image
}

/// The phone's media id for each video path, fetched once (one ~1 s query) and reused.
/// ponytail: videos added after the first lookup get no frame until Duodot restarts
private var videoIDs: [String: String]?
private let videoIDsLock = NSLock()
private func videoID(_ serial: String, _ path: String) -> String? {
    videoIDsLock.lock(); defer { videoIDsLock.unlock() }
    if videoIDs == nil {
        let (_, out) = adbOK(["-s", serial, "shell", "content query --uri content://media/external/video/media --projection _id:_data"])
        var ids: [String: String] = [:]
        for line in out.split(separator: "\n") {  // Row: 0 _id=123, _data=/storage/emulated/0/DCIM/Camera/x.mp4
            guard let i = line.range(of: "_id="), let d = line.range(of: ", _data=") else { continue }
            ids[String(line[d.upperBound...])] = String(line[i.upperBound..<d.lowerBound])
        }
        videoIDs = ids
    }
    return videoIDs?[path]
}

/// A 360 px thumbnail of a whole image file (screenshots, PNGs, saved pictures).
private func downsample(_ data: Data) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts = [kCGImageSourceThumbnailMaxPixelSize: 360, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true] as CFDictionary
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts)
}

/// Warms the next rows past the bottom edge. Only the newest few stay queued, so a fast scroll drops stale ones.
@MainActor private var prefetches: [Task<Void, Never>] = []
@MainActor func prefetchThumb(_ serial: String, _ f: PhoneFile) {
    prefetches.append(Task { _ = await thumbnail(serial, f, priority: .low) })
    if prefetches.count > 12 { prefetches.removeFirst().cancel() }
}

/// Photos grouped by month, newest month first; built once per listing, not on every redraw.
func byMonth(_ photos: [PhoneFile]) -> [(String, [PhoneFile])] {
    let f = DateFormatter()
    f.dateFormat = "LLLL yyyy"
    var out: [(String, [PhoneFile])] = []
    for p in photos {
        let m = f.string(from: p.modified)
        if out.last?.0 == m { out[out.count - 1].1.append(p) } else { out.append((m, [p])) }
    }
    return out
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

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.s4)], alignment: .leading,
                      spacing: Space.s4, pinnedViews: [.sectionHeaders]) {
                ForEach(model.months, id: \.0) { month, photos in
                    Section {
                        ForEach(photos) { cell($0) }
                    } header: {
                        Text(month).font(.text(TextSize.subhead, .semibold))
                            .padding(.top, Space.s16).padding(.bottom, Space.s8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.veil)  // pinned: soft white over the photos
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
        Thumb(serial: model.serial ?? "", file: f)
            .onAppear {  // the next two rows or so, before they scroll in
                if let i = model.photoIndex[f.id], i + 10 < model.photos.count {
                    prefetchThumb(model.serial ?? "", model.photos[i + 10])
                }
            }
            .overlay {
                if selection == f.id {
                    RoundedRectangle(cornerRadius: Radius.md).stroke(Palette.accent, lineWidth: 3)
                }
            }
            .modifier(HoverGrow())
            .contentShape(Rectangle())
            .onTapGesture { if isDoubleClick(f.id) { open(f) } else { selection = f.id } }  // select at once, open on the second click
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

/// One fixed square; the thumbnail fades in over the grey when it arrives, so nothing moves.
struct Thumb: View {
    let serial: String
    let file: PhoneFile
    @State private var image: NSImage?

    init(serial: String, file: PhoneFile) {
        self.serial = serial
        self.file = file
        _image = State(initialValue: memoryThumbnail(file))  // seen before: drawn at once
    }

    var body: some View {
        Palette.fill
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill().transition(.opacity) }
            }
            .overlay {
                if isVideo(file.name) {
                    Image(systemName: "play.circle.fill").font(.system(size: Hero.stateGlyph))
                        .foregroundStyle(Palette.background, Palette.scrim)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .task(id: file.id) {  // cancelled when the cell scrolls away
                guard image == nil else { return }
                if let saved = await savedThumbnail(file) { image = saved; return }  // from the Mac: no fade
                guard let fetched = await thumbnail(serial, file) else { return }
                withAnimation(.easeOut(duration: Motion.fade)) { image = fetched }  // new from the phone: fade in
            }
    }
}
