// Files page: browse the phone's storage and move files both ways over adb.
// adb rides alongside USB tethering (MTP can't), so this never touches the phone's USB mode.
import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import LocalAuthentication

let phoneRoot = "/storage/emulated/0"

struct PhoneFile: Identifiable, Hashable {
    let name: String
    let isDir: Bool
    let size: Int64
    let modified: Date
    var remote: String?  // full phone path when it isn't in the open folder (gallery)
    var id: String { remote ?? name }
}

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Runs adb and returns whether it exited 0, plus its output. `adb()` hides failures, transfers need them.
func adbOK(_ args: [String]) -> (Bool, String) {
    guard let adbPath else { return (false, "Needs adb. Install it in Duodot’s Settings") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adbPath)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    do { try p.run() } catch { return (false, error.localizedDescription) }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

enum PhoneState { case ready(String), none, unauthorized, noADB }

func phoneState() -> PhoneState {
    guard adbPath != nil else { return .noADB }
    var unauthorized = false
    for (serial, state) in adbPhones() {
        if state == "device" { return .ready(serial) }
        if state == "unauthorized" { unauthorized = true }
    }
    return unauthorized ? .unauthorized : .none
}

/// One line per entry: mode (drwx…), size, mtime, name. Hidden files are left out, like Finder.
func listPhone(_ serial: String, _ dir: String) -> [PhoneFile]? {
    let (ok, out) = adbOK(["-s", serial, "shell",
                           "find \(shellQuote(dir))/ -mindepth 1 -maxdepth 1 ! -name '.*' -printf '%M\\t%s\\t%T@\\t%f\\n'"])
    guard ok else { return nil }
    return out.split(separator: "\n").compactMap { line in
        let c = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
        guard c.count == 4 else { return nil }
        return PhoneFile(name: String(c[3]), isDir: c[0].hasPrefix("d"), size: Int64(c[1]) ?? 0,
                         modified: Date(timeIntervalSince1970: Double(c[2]) ?? 0))
    }
    .sorted { $0.isDir != $1.isDir ? $0.isDir : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

struct Transfer: Identifiable {
    let id = UUID()
    let name: String
    let toPhone: Bool
    var fraction = 0.0
    var error: String?
    var done = false
}

final class FilesModel: ObservableObject {
    @Published var state = PhoneState.none
    @Published var path: [String] = []        // folders below phoneRoot
    @Published var items: [PhoneFile] = []
    @Published var loading = false
    @Published var transfers: [Transfer] = []
    @Published var showPhotos = UserDefaults.standard.bool(forKey: "showPhotos") {  // reopens where you left off
        didSet { UserDefaults.standard.set(showPhotos, forKey: "showPhotos") }
    }
    @Published var photos: [PhoneFile] = [] {
        didSet {
            months = byMonth(photos)
            photoIndex = Dictionary(photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }
    private(set) var months: [(String, [PhoneFile])] = []
    private(set) var photoIndex: [String: Int] = [:]
    @Published var preview: URL?  // shown with Quick Look inside the app
    private let queue = DispatchQueue(label: "duodot.files", attributes: .concurrent)

    /// Files starts locked and locks again when you leave the page, Duodot goes to the background or the
    /// window closes. While locked nothing of the phone is kept in view: names, thumbnails, the viewer.
    @Published var locked = true  // change it with lock() / unlock()
    private var unlocking = false  // the Touch ID sheet briefly takes focus; don't lock because of it

    init() {
        for name in [NSApplication.didResignActiveNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.object is NSPanel { return }  // Quick Look, the file picker: not leaving Files
                if self?.unlocking == false { self?.lock() }
            }
        }
    }

    func lock() {
        guard !locked else { return }
        locked = true
        items = []; photos = []; preview = nil
        forgetThumbnails()
        transfers.removeAll { $0.done || $0.error != nil }  // copies in progress keep going, their names hidden
    }

    /// Touch ID, or the Mac's password, before anything of the phone is shown.
    func unlock() {
        guard locked, !unlocking else { return }
        unlocking = true
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "open your phone’s files") { ok, _ in
            DispatchQueue.main.async {
                self.unlocking = false
                guard ok else { return }
                self.locked = false
                self.reload()
            }
        }
    }

    var dir: String { ([phoneRoot] + path).joined(separator: "/") }
    var serial: String? { if case .ready(let s) = state { return s } else { return nil } }

    func reload() {
        guard !locked else { return }
        loading = true
        let dir = dir, showPhotos = showPhotos
        queue.async {
            let state = phoneState()
            var items: [PhoneFile]?
            if case .ready(let s) = state { items = showPhotos ? listPhotos(s) : listPhone(s, dir) }
            DispatchQueue.main.async {
                self.state = state
                guard !self.locked else { self.loading = false; return }  // locked while listing: drop it
                if showPhotos { self.photos = items ?? [] }
                else if dir == self.dir { self.items = items ?? [] }
                self.loading = false
            }
        }
    }

    func open(_ folder: String) { path.append(folder); items = []; reload() }

    /// Photos and videos open in Quick Look inside Duodot; anything else in its Mac app.
    func show(_ f: PhoneFile) {
        pull(f, to: tempFolder()) { url in
            guard let url else { return }
            if isMedia(f.name) { self.preview = url } else { NSWorkspace.shared.open(url) }
        }
    }
    func go(to depth: Int) { path = Array(path.prefix(depth)); items = []; reload() }

    /// Copies a phone file or folder into `dest` (a Mac folder). Calls back on the main thread.
    func pull(_ file: PhoneFile, to dest: URL, done: ((URL?) -> Void)? = nil) {
        guard let serial else { return }
        let target = dest.appendingPathComponent(file.name)
        run(name: file.name, toPhone: false, args: ["-s", serial, "pull", file.remote ?? dir + "/" + file.name, dest.path],
            total: file.size, sizeNow: { (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil }) { ok in
            done?(ok ? target : nil)
        }
    }

    /// Copies a Mac file or folder into the open phone folder.
    func push(_ url: URL) {
        guard let serial else { return }
        let remote = dir + "/" + url.lastPathComponent
        let total = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        run(name: url.lastPathComponent, toPhone: true, args: ["-s", serial, "push", url.path, dir + "/"], total: total, sizeNow: {
            Int64(adb(["-s", serial, "shell", "stat -c %s \(shellQuote(remote)) 2>/dev/null"])
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }) { ok in if ok { self.reload() } }
    }

    // ponytail: progress = size of the growing copy, polled every half second; folders show only done/not done.
    private func run(name: String, toPhone: Bool, args: [String], total: Int64,
                     sizeNow: @escaping () -> Int64?, done: @escaping (Bool) -> Void) {
        let t = Transfer(name: name, toPhone: toPhone)
        transfers.append(t)
        var finished = false
        queue.async {
            while total > 0, !finished {
                if let n = sizeNow() { self.update(t.id) { $0.fraction = min(1, Double(n) / Double(total)) } }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        queue.async {
            let (ok, out) = adbOK(args)
            finished = true
            self.update(t.id) {
                $0.done = true
                $0.fraction = 1
                if !ok { $0.error = out.split(separator: "\n").last.map(String.init) ?? "Failed" }
            }
            DispatchQueue.main.async { done(ok) }
            // Finished rows fade out of the list after a few seconds; failed ones stay.
            if ok { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.transfers.removeAll { $0.id == t.id } } }
        }
    }

    private func update(_ id: UUID, _ change: @escaping (inout Transfer) -> Void) {
        DispatchQueue.main.async {
            if let i = self.transfers.firstIndex(where: { $0.id == id }) { change(&self.transfers[i]) }
        }
    }
}

struct FilesPage: View {
    @ObservedObject var model: FilesModel
    var online = false  // the phone is plugged in and tethering
    var showGuide: () -> Void = {}
    @State private var selection: PhoneFile.ID?
    @State private var dropping = false
    @AppStorage("folderGrid") private var asGrid = false  // Folders as list rows or a grid of tiles

    var body: some View {
        if model.locked { lockedView } else { content }
    }

    /// Nothing of the phone, just a lock and a way in.
    private var lockedView: some View {
        VStack(spacing: Space.s12) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: Hero.stateGlyph)).foregroundStyle(Palette.idle)
                .accessibilityHidden(true)
            Text("Files are locked").font(.text(TextSize.title, .semibold))
            Text("Use Touch ID or your Mac’s password to see your phone’s files")
                .font(.text(TextSize.body)).foregroundStyle(Palette.textSecondary)
            Button(action: model.unlock) {
                Label("Open", systemImage: "touchid").font(.text(TextSize.body, .semibold))
                    .padding(.horizontal, Space.s20).frame(height: Control.md)
                    .foregroundStyle(Palette.background).background(Palette.text, in: Capsule())
            }
            .buttonStyle(.duodot).keyboardShortcut(.defaultAction).padding(.top, Space.s8)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }

    private var content: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Palette.border).frame(height: 1)
            switch model.state {
            case .ready: if model.showPhotos { PhotoGrid(model: model) } else { list }
            case .unauthorized: message("lock.iphone", "Allow this Mac on your phone",
                                        "Tap Allow on “Allow USB debugging?” and tick Always allow")
            case .noADB: message("wrench.and.screwdriver", "One small thing is missing", "Files needs adb, a free tool from Google. Duodot can install it for you")
            case .none: message("cable.connector", model.loading ? "Looking for your phone…" : online ? "Turn on USB debugging" : "Plug in your phone",
                                model.loading ? "Files use the same cable as the internet"
                                    : online ? "Your internet works without it, but Files needs it" : "Files needs USB debugging turned on")
            }
            if !model.transfers.isEmpty { transfers }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .quickLookPreview($model.preview)
        .onAppear { SmoothWheel.install() }
        .task {  // keeps looking until a phone is ready, so approving on the phone is enough
            model.reload()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if model.serial == nil && !model.locked { model.reload() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: Space.s8) {
            if model.showPhotos {
                Text("Photos").font(.text(TextSize.title, .bold)).padding(.leading, Space.s8)
            } else {
                folderPath
            }
            Spacer()
            if model.loading { ProgressView().controlSize(.small) }
            if !model.showPhotos { layoutSwitch }
            modeSwitch
            if !model.showPhotos {
                Button(action: upload) {
                    Label("Send to phone", systemImage: "arrow.up").font(.text(TextSize.body, .semibold))
                        .padding(.horizontal, Space.s16).frame(height: Control.md)
                        .foregroundStyle(Palette.background).background(Palette.text, in: Capsule())
                }
                .buttonStyle(.duodot).disabled(model.serial == nil)
            }
        }
        .padding(.horizontal, Space.s24).padding(.top, Space.s48).padding(.bottom, Space.s16)
    }

    /// Folders | Photos
    private var modeSwitch: some View {
        HStack(spacing: Space.s2) {
            ForEach([false, true], id: \.self) { photos in
                Button {
                    model.showPhotos = photos
                    model.reload()
                } label: {
                    Text(photos ? "Photos" : "Folders").font(.text(TextSize.callout, .semibold))
                        .padding(.horizontal, Space.s12).frame(height: Control.sm)
                        .foregroundStyle(model.showPhotos == photos ? Palette.text : Palette.textSecondary)
                        .background(model.showPhotos == photos ? Palette.background : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.duodot)
                .accessibilityAddTraits(model.showPhotos == photos ? .isSelected : [])
            }
        }
        .padding(Space.s2)
        .background(Palette.fill, in: Capsule())
    }

    private var folderPath: some View {
        HStack(spacing: Space.s8) {
            Button { model.go(to: model.path.count - 1) } label: {
                Image(systemName: "chevron.left").font(.system(size: IconSize.md, weight: .semibold))
                    .frame(width: Control.md, height: Control.md)
            }
            .buttonStyle(.duodot).disabled(model.path.isEmpty)
            .foregroundStyle(model.path.isEmpty ? Palette.idle : Palette.text)
            .accessibilityLabel("Back")

            // Breadcrumb: Phone › DCIM › Camera, each part opens that folder.
            ForEach(Array((["Phone"] + model.path).enumerated()), id: \.offset) { i, part in
                if i > 0 { Image(systemName: "chevron.right").font(.system(size: IconSize.sm)).foregroundStyle(Palette.textTertiary) }
                Button(part) { model.go(to: i) }
                    .buttonStyle(.duodot)
                    .font(.text(i == model.path.count ? TextSize.title : TextSize.subhead, i == model.path.count ? .bold : .regular))
                    .foregroundStyle(i == model.path.count ? Palette.text : Palette.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private var list: some View {
        ScrollView {
            if asGrid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: Space.s12)], spacing: Space.s16) {
                    ForEach(model.items) { f in tile(f) }
                }
                .padding(.horizontal, Space.s24).padding(.vertical, Space.s16)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { f in row(f) }
                }
                .padding(.horizontal, Space.s16).padding(.vertical, Space.s8)
            }
            if model.items.isEmpty && !model.loading {
                Text("Empty folder. Drop files here to send them to the phone")
                    .font(.text(TextSize.body)).foregroundStyle(Palette.textTertiary).padding(Space.s48)
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: Radius.lg).stroke(Palette.accent, lineWidth: 2)
                    .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: Radius.lg))
                    .overlay(Text("Drop to send to \(model.path.last ?? "Phone")").font(.text(TextSize.subhead, .semibold)))
                    .padding(Space.s8).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { model.push(url) } }
                }
            }
            return true
        }
    }

    private func row(_ f: PhoneFile) -> some View {
        HStack(spacing: Space.s12) {
            Image(systemName: f.isDir ? "folder.fill" : icon(f.name))
                .font(.system(size: IconSize.lg)).frame(width: IconSize.xl)
                .foregroundStyle(f.isDir ? Palette.accent : Palette.textSecondary)
            Text(f.name).font(.text(TextSize.body)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(f.isDir ? "—" : ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file))
                .font(.text(TextSize.callout)).foregroundStyle(Palette.textTertiary)
                .frame(width: 90, alignment: .trailing)
            Text(f.modified.formatted(date: .abbreviated, time: .shortened))
                .font(.text(TextSize.callout)).foregroundStyle(Palette.textTertiary)
                .frame(width: 170, alignment: .trailing)
        }
        .padding(.horizontal, Space.s12).frame(height: Control.lg)
        .background(selection == f.id ? Palette.fill : Color.clear, in: RoundedRectangle(cornerRadius: Radius.md))
        .modifier(ItemActions(f: f, model: model, selection: $selection, open: openItem))
    }

    /// Grid tile: a square (the photo itself for pictures, an icon otherwise) with the name under it.
    private func tile(_ f: PhoneFile) -> some View {
        VStack(spacing: Space.s8) {
            if !f.isDir && (isVideo(f.name) || UTType(filenameExtension: (f.name as NSString).pathExtension)?.conforms(to: .image) == true) {
                Thumb(serial: model.serial ?? "", file: PhoneFile(name: f.name, isDir: false, size: f.size, modified: f.modified,
                                                                remote: model.dir + "/" + f.name))
            } else {
                Palette.surface.aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: f.isDir ? "folder.fill" : icon(f.name)).font(.system(size: Hero.stateGlyph))
                            .foregroundStyle(f.isDir ? Palette.accent : Palette.textSecondary)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            }
            Text(f.name).font(.text(TextSize.footnote)).lineLimit(2).multilineTextAlignment(.center)
                .truncationMode(.middle).frame(maxWidth: .infinity)
        }
        .padding(Space.s4)
        .background(selection == f.id ? Palette.fill : Color.clear, in: RoundedRectangle(cornerRadius: Radius.lg))
        .modifier(ItemActions(f: f, model: model, selection: $selection, open: openItem))
    }

    /// List | Grid for the Folders view.
    private var layoutSwitch: some View {
        HStack(spacing: Space.s2) {
            ForEach([false, true], id: \.self) { grid in
                Button { asGrid = grid } label: {
                    Image(systemName: grid ? "square.grid.2x2" : "list.bullet").font(.system(size: IconSize.sm, weight: .semibold))
                        .frame(width: Control.sm, height: Control.sm)
                        .foregroundStyle(asGrid == grid ? Palette.text : Palette.textSecondary)
                        .background(asGrid == grid ? Palette.background : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.duodot)
                .accessibilityLabel(grid ? "Grid" : "List")
                .accessibilityAddTraits(asGrid == grid ? .isSelected : [])
                .help(grid ? "Show as grid" : "Show as list")
            }
        }
        .padding(Space.s2)
        .background(Palette.fill, in: Capsule())
    }

    private var transfers: some View {
        VStack(spacing: Space.s8) {
            ForEach(model.transfers) { t in
                HStack(spacing: Space.s12) {
                    Image(systemName: t.toPhone ? "arrow.up" : "arrow.down").font(.system(size: IconSize.sm, weight: .bold))
                        .foregroundStyle(t.error == nil ? Palette.accent : Palette.danger)
                    Text(t.name).font(.text(TextSize.callout)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let e = t.error {
                        Text(e).font(.text(TextSize.footnote)).foregroundStyle(Palette.danger).lineLimit(1)
                    } else {
                        // Drawn bar: ImageRenderer screenshots can't draw the native ProgressView.
                        Capsule().fill(Palette.fill).frame(width: 160, height: Space.s4)
                            .overlay(alignment: .leading) {
                                Capsule().fill(Palette.accent).frame(width: 160 * t.fraction, height: Space.s4)
                            }
                            .accessibilityLabel(t.done ? "Done" : "\(Int(t.fraction * 100)) percent")
                    }
                }
            }
        }
        .padding(.horizontal, Space.s24).padding(.vertical, Space.s16)
        .background(Palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }

    private func message(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: Space.s12) {
            Spacer()
            Image(systemName: symbol).font(.system(size: Hero.stateGlyph)).foregroundStyle(Palette.idle)
            Text(title).font(.text(TextSize.title, .semibold))
            Text(detail).font(.text(TextSize.body)).foregroundStyle(Palette.textSecondary)
            HStack(spacing: Space.s24) {
                Button("Show me how", action: showGuide)
                Button("Try again") { model.reload() }
            }
            .buttonStyle(.duodot)
            .font(.text(TextSize.body, .semibold)).foregroundStyle(Palette.accent).padding(.top, Space.s8)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }


    private func openItem(_ f: PhoneFile) {
        if f.isDir { model.open(f.name); return }
        model.show(f)
    }

    private func upload() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Send"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(model.push)
    }

    private func icon(_ name: String) -> String {
        let t = UTType(filenameExtension: (name as NSString).pathExtension)
        if t?.conforms(to: .image) == true { return "photo" }
        if t?.conforms(to: .movie) == true { return "film" }
        if t?.conforms(to: .audio) == true { return "music.note" }
        if t?.conforms(to: .archive) == true { return "doc.zipper" }
        return "doc"
    }
}

/// A fresh temp folder per pull, so two files with the same name never collide.
func tempFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("duodot/\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Drag to Finder: Finder asks for the file when it is dropped; we pull it then.
func phoneDrag(_ f: PhoneFile, _ model: FilesModel) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.suggestedName = f.name
    let type = f.isDir ? UTType.folder : (UTType(filenameExtension: (f.name as NSString).pathExtension) ?? .data)
    provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
        DispatchQueue.main.async {
            model.pull(f, to: tempFolder()) { url in
                completion(url, false, url == nil ? CocoaError(.fileReadUnknown) : nil)
            }
        }
        return nil
    }
    return provider
}

/// A mouse wheel moves a scroll view a few points per notch, instantly, so a photo grid feels stiff.
/// This glides each notch instead. Trackpads (precise deltas) keep the native scrolling untouched.
enum SmoothWheel {
    private static var installed = false, target: CGFloat = 0, last = Date.distantPast

    static func install() {
        guard !installed else { return }
        installed = true
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard !e.hasPreciseScrollingDeltas, e.scrollingDeltaY != 0, let window = e.window ?? NSApp.keyWindow,
                  let sv = window.contentView?.hitTest(e.window == nil ? window.mouseLocationOutsideOfEventStream : e.locationInWindow)?
                    .enclosingScrollView else { return e }
            glide(sv, lines: e.scrollingDeltaY)
            return nil
        }
    }

    static func glide(_ sv: NSScrollView, lines: CGFloat) {
        let clip = sv.contentView
        let maxY = max(0, (sv.documentView?.frame.height ?? 0) - clip.bounds.height)
        if Date().timeIntervalSince(last) > Motion.wheel * 1.5 { target = clip.bounds.origin.y }  // a new spin starts from here
        last = Date()
        target = min(max(target - lines * Scroll.wheelStep, 0), maxY)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Motion.wheel
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.3, 1)  // fast start, soft stop: follows the wheel without lag
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: target))
        }
    }
}

/// Click, double-click, drag to Finder, context menu and VoiceOver actions, shared by rows and tiles.
struct ItemActions: ViewModifier {
    let f: PhoneFile
    let model: FilesModel
    @Binding var selection: PhoneFile.ID?
    let open: (PhoneFile) -> Void

    func body(content: Content) -> some View {
        content
            .modifier(HoverFill())
            .contentShape(Rectangle())
            .onTapGesture { if isDoubleClick(f.id) { open(f) } else { selection = f.id } }
            .onDrag { phoneDrag(f, model) }
            .contextMenu {
                Button("Open") { open(f) }
                Button("Save to Downloads") { save() }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Open") { open(f) }
            .accessibilityAction(named: "Save to Downloads") { save() }
    }

    private func save() {
        model.pull(f, to: downloads) { if let url = $0 { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    }
}

/// One tap handler instead of a single- plus a double-click gesture: with both, SwiftUI holds every single
/// click until the double-click time has passed (~0.35 s) before selecting. Here the first click selects at
/// once and a second click on the same item, within the Mac's double-click time, opens it.
@MainActor private var lastClick = (id: "", at: Date.distantPast)
@MainActor func isDoubleClick(_ id: String) -> Bool {
    let double = lastClick.id == id && Date().timeIntervalSince(lastClick.at) < NSEvent.doubleClickInterval
    lastClick = double ? ("", .distantPast) : (id, Date())  // a third click starts over
    return double
}

func isMedia(_ name: String) -> Bool {
    guard let t = UTType(filenameExtension: (name as NSString).pathExtension) else { return false }
    return t.conforms(to: .image) || t.conforms(to: .audiovisualContent)
}

var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
