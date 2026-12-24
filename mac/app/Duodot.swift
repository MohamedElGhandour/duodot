// Duodot Mac app: a main window (sidebar + status) and a menu bar panel.
// The engine (duodot, Rust) runs as a root LaunchDaemon; this app only reads its
// status socket and installs/removes the daemon through the macOS admin prompt.
import SwiftUI
import Foundation
import ServiceManagement

let socketPath = "/var/run/duodot.sock"
let plistPath = "/Library/LaunchDaemons/app.duodot.core.plist"
// Month totals, written by the engine: one "YYYY-MM <bytes in> <bytes out>" line per month.
let usagePath = "/Library/Application Support/Duodot/usage"

struct Status {
    var on = false          // daemon installed
    var connected = false
    var address = ""
    var gateway = ""
    var device = ""
    var blocked = ""        // id of an attached phone nobody has approved yet
    var connecting = false  // phone found or being switched to tethering, not online yet
    var hasUsage = false    // engine new enough to count bytes
    var sessionIn: Int64 = 0  // bytes during this connection
    var sessionOut: Int64 = 0
    var since: Date?          // when this connection came up
    var months: [String: (down: Int64, up: Int64)] = [:]  // "2026-12" -> totals

    // "SAMSUNG SAMSUNG_Android (04e8:6864)" -> "Samsung phone"
    var phoneName: String {
        guard let maker = device.split(separator: " ").first else { return "Connected" }
        return maker.prefix(1).uppercased() + maker.dropFirst().lowercased() + " phone"
    }
}

func readUsage() -> [String: (down: Int64, up: Int64)] {
    guard let text = try? String(contentsOfFile: usagePath, encoding: .utf8) else { return [:] }
    var months: [String: (down: Int64, up: Int64)] = [:]
    for line in text.split(separator: "\n") {
        let cols = line.split(separator: " ")
        guard cols.count == 3, let down = Int64(cols[1]), let up = Int64(cols[2]) else { continue }
        months[String(cols[0])] = (down, up)
    }
    return months
}

// Reads one status line: "state=connected\taddress=…\t…".
func readStatus() -> Status {
    var s = Status(on: FileManager.default.fileExists(atPath: plistPath), months: readUsage())
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return s }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for (i, b) in socketPath.utf8.enumerated() where i < buf.count - 1 { buf[i] = b }
    }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard ok == 0 else { return s }
    var bytes = [UInt8](repeating: 0, count: 1024)
    let n = read(fd, &bytes, bytes.count)
    guard n > 0 else { return s }
    for pair in String(decoding: bytes[0..<n], as: UTF8.self).split(separator: "\t") {
        let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard kv.count == 2 else { continue }
        if kv[0] == "state" { s.connected = kv[1] == "connected" }
        if kv[0] == "address" && kv[1] != "-" { s.address = kv[1] }
        if kv[0] == "gateway" && kv[1] != "-" { s.gateway = kv[1] }
        // This goes into an admin command, so accept nothing but an id.
        if kv[0] == "blocked", kv[1] != "-", kv[1].allSatisfy({ "0123456789abcdef-".contains($0) }) { s.blocked = String(kv[1]) }
        if kv[0] == "device" && kv[1] != "-" { s.device = kv[1] }
        if kv[0] == "bytes_in" { s.sessionIn = Int64(kv[1]) ?? 0; s.hasUsage = true }
        if kv[0] == "bytes_out" { s.sessionOut = Int64(kv[1]) ?? 0 }
        if kv[0] == "since", let t = TimeInterval(kv[1]), t > 0 { s.since = Date(timeIntervalSince1970: t) }
    }
    return s
}

// Runs the bundled engine as root through the standard macOS password prompt.
// osascript, not NSAppleScript: this runs off the main thread, where
// NSAppleScript is unsafe and failed silently. Returns an error message or nil.
func runEngine(_ command: String) -> String? {
    guard let engine = Bundle.main.path(forAuxiliaryExecutable: "duodot-engine") else {
        return "Engine missing from the app"
    }
    let quoted = "'" + engine.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let script = "do shell script \"\(quoted) \(command)\" with administrator privileges"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    let err = Pipe()
    p.standardError = err
    p.standardOutput = FileHandle.nullDevice
    do { try p.run() } catch { return error.localizedDescription }
    p.waitUntilExit()
    if p.terminationStatus == 0 { return nil }
    let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    if message.contains("-128") { return nil } // user pressed Cancel
    return message.trimmingCharacters(in: .whitespacesAndNewlines)
}

// Auto-tethering: switch the phone into USB tethering over ADB (USB debugging).
// ponytail: uses the adb already on the Mac (Android Studio / Homebrew); bundle adb when we ship to others.
let adbPath: String? = [
    NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
    "/opt/homebrew/bin/adb",
    "/usr/local/bin/adb",
].first { FileManager.default.isExecutableFile(atPath: $0) }

@discardableResult
func adb(_ args: [String]) -> String {
    guard let adbPath else { return "" }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adbPath)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Phones adb can see, with their state ("device" = approved, "unauthorized"). Android emulators are left out.
func adbPhones() -> [(serial: String, state: String)] {
    adb(["devices"]).split(separator: "\n").dropFirst().compactMap { line in
        let cols = line.split(separator: "\t")
        guard cols.count == 2, !cols[0].hasPrefix("emulator-") else { return nil }
        return (String(cols[0]), String(cols[1]))
    }
}

// Turns on USB tethering on every authorized phone that has it off.
// Returns true if a phone is plugged in but hasn't approved this Mac for USB debugging.
func startTethering() -> Bool {
    var needsApproval = false
    for (serial, state) in adbPhones() {
        if state == "unauthorized" { needsApproval = true; continue }
        guard state == "device" else { continue }
        if adb(["-s", serial, "shell", "svc usb getFunctions"]).contains("rndis") { continue }
        adb(["-s", serial, "shell", "svc usb setFunctions rndis"])
    }
    return needsApproval
}

final class Model: ObservableObject {
    @Published var status = Status()
    @Published var error = ""
    @Published var autoTether = UserDefaults.standard.object(forKey: "autoTether") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoTether, forKey: "autoTether") }
    }
    private var timer: Timer?
    @Published var needsApproval = false
    @Published var sounds = UserDefaults.standard.object(forKey: "sounds") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sounds, forKey: "sounds") }
    }
    // Open at login: on by default (set once on first launch), then whatever the switch says.
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled {
        didSet {
            guard openAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do { try openAtLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            catch { self.error = "Couldn't change Open at login: \(error.localizedDescription)" }
            loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
        }
    }
    @Published var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    @Published var tethering = false  // adb is switching the phone to USB tethering right now
    /// Online, but without USB debugging: worth a hint, because Files won't work.
    @Published var debuggingOff = false
    private var lastTry = Date.distantPast
    private var lastCheck = Date.distantPast
    private var waitingSince: Date?
    // Backup: show how to turn on tethering by hand when Duodot can't do it.
    var showGuide: Bool {
        guard status.on, !status.connected, status.device.isEmpty else { return false }  // phone found: no need
        if !autoTether || adbPath == nil || needsApproval { return true }
        return Date().timeIntervalSince(waitingSince ?? Date()) > 15 // auto-start didn't work
    }
    private let adbQueue = DispatchQueue(label: "duodot.adb")
    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }
    private var loaded = false

    func refresh() {
        let was = status.connected
        status = readStatus()
        status.connecting = status.on && !status.connected && status.blocked.isEmpty && (!status.device.isEmpty || tethering)
        // Sound when the link changes (not on the first read at launch).
        if loaded, sounds, was != status.connected { NSSound(named: status.connected ? "Glass" : "Funk")?.play() }
        loaded = true
        // On, phone not tethering yet: ask it to start. At most every 10 s so a phone
        // that refuses (or a user who just turned it off) isn't hammered.
        if status.connected || !status.on { needsApproval = false; waitingSince = nil }
        else if waitingSince == nil { waitingSince = Date() }
        if !status.connected { debuggingOff = false }
        else if Date().timeIntervalSince(lastCheck) > 10, !UserDefaults.standard.bool(forKey: "debuggingHintClosed") {
            lastCheck = Date()
            adbQueue.async {
                let off = !adbPhones().contains { $0.state == "device" }
                DispatchQueue.main.async { self.debuggingOff = off && self.status.connected }
            }
        }
        guard autoTether, adbPath != nil, status.on, !status.connected, status.blocked.isEmpty,
              Date().timeIntervalSince(lastTry) > 10 else { return }
        lastTry = Date()
        tethering = true
        status.connecting = true
        adbQueue.async {
            let approval = startTethering()
            DispatchQueue.main.async { self.needsApproval = approval; self.tethering = false }
        }
    }
    func toggle() { engine(status.on ? "uninstall" : "install") }
    /// Approve the attached phone. Asks for the Mac password, once per phone.
    func allow() { if !status.blocked.isEmpty { engine("trust \(status.blocked)") } }

    private func engine(_ command: String) {
        error = ""
        DispatchQueue.global().async {
            let message = runEngine(command)
            DispatchQueue.main.async {
                self.error = message ?? ""
                self.refresh()
            }
        }
    }
}

// The white card shown when the menu bar icon is clicked. Always light mode.
// All sizes come from Tokens.swift (Clutch's scales).
struct Panel: View {
    let status: Status
    var error = ""
    let toggle: () -> Void
    var allow: () -> Void = {}
    let quit: () -> Void

    private var title: String {
        !status.on ? "Off" : !status.blocked.isEmpty ? "Allow this phone?" : status.connected ? "Connected" : status.connecting ? "Connecting…" : "Waiting for phone"
    }
    private var detail: String {
        if !status.on { return "Turn on to use your phone's internet" }
        if !status.blocked.isEmpty { return "\(status.phoneName). Only allow it if it's yours." }
        if status.connected { return status.address.isEmpty ? "Online through your phone" : status.address }
        if status.connecting { return status.device.isEmpty ? "Turning on USB tethering" : "Getting online through your phone" }
        return "Turn on USB tethering on your phone"
    }

    var body: some View {
        VStack(spacing: Space.s24) {
            HStack {
                Text("Duodot").font(.text(TextSize.headline, .semibold))
                Spacer()
                Button("Quit", action: quit)
                    .buttonStyle(.duodot)
                    .font(.text(TextSize.callout))
                    .foregroundStyle(Palette.textTertiary)
            }

            VStack(spacing: Space.s12) {
                StatusMark(connected: status.connected, connecting: status.connecting, compact: true)
                Text(title).font(.text(TextSize.title, .semibold))
                Text(detail).font(.text(TextSize.body)).foregroundStyle(Palette.textSecondary)
                if !error.isEmpty {
                    Text(error)
                        .font(.text(TextSize.caption))
                        .foregroundStyle(Palette.danger)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                }
            }

            if !status.blocked.isEmpty {
                Button(action: allow) {
                    Text("Allow this phone")
                        .font(.text(TextSize.body, .semibold))
                        .frame(maxWidth: .infinity, minHeight: Control.lg)
                        .foregroundStyle(Palette.background)
                        .background(Palette.text, in: RoundedRectangle(cornerRadius: Radius.lg))
                }
                .buttonStyle(.duodot)
            }
            Button(action: toggle) {
                Text(status.on ? "Turn off" : "Turn on")
                    .font(.text(TextSize.body, .semibold))
                    .frame(maxWidth: .infinity, minHeight: Control.lg)
                    .foregroundStyle(status.on ? Palette.text : Palette.background)
                    .background(status.on ? Palette.fill : Palette.text,
                                in: RoundedRectangle(cornerRadius: Radius.lg))
            }
            .buttonStyle(.duodot)
        }
        .padding(Space.s32)
        .frame(width: 380)
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .environment(\.colorScheme, .light)
    }
}

// The main window: a light sidebar with the features, and the Internet page.
struct MainWindow: View {
    let status: Status
    var error = ""
    @Binding var autoTether: Bool
    var openAtLogin: Binding<Bool> = .constant(true)
    var loginNeedsApproval = false
    var sounds: Binding<Bool> = .constant(true)
    var needsApproval = false
    var showGuide = false
    var debuggingOff = false
    let toggle: () -> Void
    var allow: () -> Void = {}
    @State private var guideOpen = false
    @AppStorage("debuggingHintClosed") private var hintClosed = false
    @AppStorage("page") private var page = "Internet"  // reopens where you left off
    @StateObject private var files = FilesModel()

    private let features: [(String, String, Bool)] = [
        ("Internet", "antenna.radiowaves.left.and.right", true),
        ("Files", "folder", true),
        ("Camera", "camera", false),
        ("Screen", "iphone", false),
    ]
    private var title: String {
        !status.on ? "Off" : !status.blocked.isEmpty ? "Allow this phone?" : status.connected ? "Connected" : status.connecting ? "Connecting…" : "Waiting for phone"
    }
    private var detail: String {
        if !status.on { return "Turn on to use your phone's internet on this Mac" }
        if !status.blocked.isEmpty { return "\(status.phoneName) wants to be this Mac's internet. Only allow it if it's yours." }
        if status.connected { return "Your Mac is online through your phone" }
        if status.connecting {
            return status.device.isEmpty ? "Turning on USB tethering on your phone" : "Phone found, getting online through it"
        }
        return "Plug in your phone with a cable"
    }

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar
            VStack(alignment: .leading, spacing: Space.s4) {
                Text("Duodot").font(.text(TextSize.title, .bold))
                .padding(.horizontal, Space.s12).padding(.top, Space.s48).padding(.bottom, Space.s24)

                ForEach(features, id: \.0) { f in sidebarRow(f.0, f.1, enabled: f.2) }
                Spacer()
                sidebarRow("Settings", "gearshape", enabled: true)
            }
            .padding(Space.s16)
            .frame(width: 250)
            .background(Palette.background)
            .overlay(alignment: .trailing) { Rectangle().fill(Palette.border).frame(width: 1) }

            if page == "Files" { FilesPage(model: files, online: status.connected) { guideOpen = true } } else if page == "Settings" { settings } else { internet }
        }
        .foregroundStyle(Palette.text)
        .environment(\.colorScheme, .light)
        // Opens by itself when the guide becomes needed (once per wait); "Show me how" reopens it.
        .onChange(of: showGuide) { _, needed in guideOpen = needed }
        .onChange(of: page) { _, now in if now != "Files" { files.lock() } }  // leaving Files locks it
        .onAppear { guideOpen = showGuide }
        .sheet(isPresented: $guideOpen) {
            SetupGuide(full: adbPath != nil || status.connected || page != "Internet") { guideOpen = false }
            .padding(Space.s32)
            .background(Palette.background)
            .foregroundStyle(Palette.text)
            .environment(\.colorScheme, .light)
        }
    }

    private func sidebarRow(_ name: String, _ icon: String, enabled: Bool) -> some View {
        Button { page = name } label: {
            HStack(spacing: Space.s12) {
                Image(systemName: icon).font(.system(size: IconSize.md)).frame(width: IconSize.xl)
                Text(name).font(.text(TextSize.body, page == name ? .semibold : .regular))
                Spacer()
                if !enabled {
                    Text("Soon").font(.text(TextSize.caption, .medium))
                        .padding(.horizontal, Space.s8).padding(.vertical, Space.s2)
                        .background(Palette.fill, in: Capsule())
                }
            }
            .foregroundStyle(enabled ? Palette.text : Palette.textTertiary)
            .padding(.horizontal, Space.s12).frame(height: Control.lg)
            .background(page == name ? Palette.fill : Color.clear, in: RoundedRectangle(cornerRadius: Radius.lg))
            .contentShape(Rectangle())
        }
        .buttonStyle(.duodotRow)
        .disabled(!enabled)
        .accessibilityAddTraits(page == name ? .isSelected : [])
    }

    // Settings: the app's switches, grouped, plus what's installed.
    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s32) {
                Text("Settings").font(.text(TextSize.display, .bold))

                settingsSection("General") {
                    settingsSwitch("Open Duodot when I log in",
                                   "Duodot opens and waits for your phone, so you don't have to start it.",
                                   isOn: openAtLogin)
                    if loginNeedsApproval {
                        Button("Allow Duodot in Login Items") { SMAppService.openSystemSettingsLoginItems() }
                            .buttonStyle(.duodot)
                            .font(.text(TextSize.footnote, .semibold))
                            .foregroundStyle(Palette.warning)
                    }
                    Divider()
                    settingsSwitch("Play sounds",
                                   "A short sound when the phone connects or disconnects.",
                                   isOn: sounds)
                }

                settingsSection("Phone") {
                    settingsSwitch("Turn on USB tethering for me",
                                   adbPath == nil ? "Needs adb (Android Studio or Homebrew)."
                                                  : "Switches the phone to USB tethering when you plug it in. Needs USB debugging.",
                                   isOn: $autoTether)
                        .disabled(adbPath == nil)
                    Button("How to turn on USB debugging") { guideOpen = true }
                        .buttonStyle(.duodot)
                        .font(.text(TextSize.footnote, .semibold))
                        .foregroundStyle(Palette.accent)
                }

                settingsSection("About") {
                    settingsValue("Version", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                    Divider()
                    settingsValue("Engine", status.on ? "Installed, runs at startup" : "Not installed")
                    Divider()
                    settingsValue("adb", adbPath ?? "Not found")
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, Space.s48).padding(.vertical, Space.s48)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
    }

    private func settingsSection<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            Text(title).font(.text(TextSize.footnote, .semibold)).foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, Space.s4)
            VStack(alignment: .leading, spacing: Space.s12) { content() }
                .padding(Space.s16)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Palette.border))
        }
    }

    private func settingsSwitch(_ title: String, _ note: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(title).font(.text(TextSize.body, .medium))
                Text(note).font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(DrawnSwitch())
    }

    private func settingsValue(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.text(TextSize.body, .medium))
            Spacer()
            Text(value).font(.text(TextSize.body)).foregroundStyle(Palette.textSecondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }

    private var internet: some View {
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: Space.s16) {
                    StatusMark(connected: status.connected, connecting: status.connecting, compact: false)
                    Text(title).font(.text(TextSize.display, .bold)).padding(.top, Space.s8)
                    Text(detail).font(.text(TextSize.subhead)).foregroundStyle(Palette.textSecondary)
                    if status.on && !status.connected && status.device.isEmpty && status.blocked.isEmpty {
                        Button("First time? Set up your phone") { guideOpen = true }
                            .buttonStyle(.duodot)
                            .font(.text(TextSize.body, .semibold))
                            .foregroundStyle(Palette.accent)
                    }
                    if !error.isEmpty {
                        Text(error).font(.text(TextSize.callout))
                            .foregroundStyle(Palette.danger)
                            .multilineTextAlignment(.center).lineLimit(4).frame(maxWidth: 460)
                    }
                    if !status.blocked.isEmpty {
                        Button(action: allow) {
                            Text("Allow this phone")
                                .font(.text(TextSize.body, .semibold))
                                .frame(width: 240, height: Control.lg)
                                .foregroundStyle(Palette.background)
                                .background(Palette.text, in: Capsule())
                        }
                        .buttonStyle(.duodot)
                        .padding(.top, Space.s12)
                    }
                    Button(action: toggle) {
                        Text(status.on ? "Turn off" : "Turn on")
                            .font(.text(TextSize.body, .semibold))
                            .frame(width: 240, height: Control.lg)
                            .foregroundStyle(status.on ? Palette.text : Palette.background)
                            .background(status.on ? Palette.fill : Palette.text, in: Capsule())
                    }
                    .buttonStyle(.duodot)
                    .padding(.top, Space.s12)

                    if needsApproval {
                        Text("On your phone, tap Allow on “Allow USB debugging?” and tick Always allow")
                            .font(.text(TextSize.footnote))
                            .foregroundStyle(Palette.warning)
                    }
                    if debuggingOff && !hintClosed { debuggingHint }
                }
                Spacer()
                // Usage as two white panels, the phone details as a quiet line under them.
                VStack(spacing: Space.s16) {
                    if status.hasUsage || !status.months.isEmpty {
                        HStack(alignment: .top, spacing: Space.s16) {
                            if status.connected && status.hasUsage { SessionPanel(status: status) }
                            MonthPanel(months: status.months)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if status.connected {
                        HStack(spacing: Space.s8) {
                            Label(status.phoneName, systemImage: "iphone")
                            Text("·")
                            Text("IP \(status.address.isEmpty ? "—" : status.address)")
                            Text("·")
                            Text("Gateway \(status.gateway.isEmpty ? "—" : status.gateway)")
                        }
                        .font(.text(TextSize.footnote)).foregroundStyle(Palette.textTertiary)
                    }
                }
                .padding(Space.s32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
    }

    /// Online without USB debugging: say what they're missing, once.
    private var debuggingHint: some View {
        HStack(spacing: Space.s8) {
            Image(systemName: "folder").foregroundStyle(Palette.accent).accessibilityHidden(true)
            Text("Turn on USB debugging to use Files too")
            Button("Show me how") { guideOpen = true }
                .buttonStyle(.duodot).fontWeight(.semibold).foregroundStyle(Palette.accent)
            Button { hintClosed = true } label: {
                Image(systemName: "xmark").foregroundStyle(Palette.textTertiary).contentShape(Rectangle())
            }
            .buttonStyle(.duodot).accessibilityLabel("Don't show this again")
        }
        .font(.text(TextSize.footnote))
        .padding(.horizontal, Space.s16).frame(height: Control.md)
        .background(Palette.accentSoft, in: Capsule())
    }
}

/// How to set up the phone: USB debugging for everything, or just tethering for the internet.
struct SetupGuide: View {
    @State var full = adbPath != nil  // without adb on the Mac, only the internet can work
    var hasADB = adbPath != nil
    @State private var copied = false
    let done: () -> Void

    var body: some View {
        VStack(spacing: Space.s24) {
            Text("Set up your phone").font(.text(TextSize.title, .bold))
            HStack(spacing: Space.s12) {
                choice("Full experience", "Internet and Files. Connects by itself.", badge: "Recommended", on: full) { full = true }
                choice("Internet only", "You turn on USB tethering yourself.", badge: nil, on: !full) { full = false }
            }
            PhoneSteps(steps: full ? PhoneSteps.debugging : PhoneSteps.tethering)
            VStack(alignment: .leading, spacing: Space.s12) {
                if full {
                    if !hasADB { adbNote; Divider() }
                    note("lock.shield", "Only allow your own Mac", "USB debugging gives a computer a lot of control over the phone.")
                    note("hand.raised", "Can’t turn it on?", "Samsung’s Auto Blocker may be blocking it. It’s in Settings → Security and privacy.")
                } else {
                    note("folder", "Files won’t work this way", "You can switch to the full experience whenever you like.")
                    note("bolt", "Skip these steps next time", "Developer options → Default USB configuration → USB tethering.")
                }
            }
            .padding(Space.s16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
            Button(action: done) {
                Text("Done")
                    .font(.text(TextSize.body, .semibold))
                    .frame(width: 160, height: Control.lg)
                    .foregroundStyle(Palette.background)
                    .background(Palette.text, in: Capsule())
            }
            .buttonStyle(.duodot)
            .keyboardShortcut(.defaultAction)
        }
        .frame(width: 560)
    }

    private func note(_ icon: String, _ title: String, _ detail: String, tint: Color = Palette.textSecondary) -> some View {
        HStack(alignment: .top, spacing: Space.s12) {
            Image(systemName: icon).font(.system(size: IconSize.md)).foregroundStyle(tint)
                .frame(width: IconSize.xl).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(title).font(.text(TextSize.callout, .semibold))
                Text(detail).font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The one thing missing on the Mac, with the command ready to copy.
    private var adbNote: some View {
        HStack(spacing: Space.s12) {
            note("wrench.and.screwdriver", "Your Mac needs adb first",
                 "With Homebrew, paste the command in Terminal. Or install Android Studio. Then reopen Duodot.", tint: Palette.warning)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("brew install android-platform-tools", forType: .string)
                copied = true
            } label: {
                Text(copied ? "Copied" : "Copy command").font(.text(TextSize.footnote, .semibold))
                    .padding(.horizontal, Space.s12).frame(height: Control.sm)
                    .background(Palette.fill, in: Capsule())
            }
            .buttonStyle(.duodot)
        }
    }

    private func choice(_ title: String, _ detail: String, badge: String?, on: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(spacing: Space.s8) {
                    Text(title).font(.text(TextSize.body, .semibold))
                    if let badge {
                        Text(badge).font(.text(TextSize.caption, .semibold)).foregroundStyle(Palette.accent)
                            .padding(.horizontal, Space.s8).padding(.vertical, Space.s2)
                            .background(Palette.accentSoft, in: Capsule())
                    }
                }
                Text(detail).font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.s16)
            .background(on ? Palette.background : Palette.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(on ? Palette.accent : Palette.border, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.duodot)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Three drawn Samsung screens with what to tap.
struct PhoneSteps: View {
    struct Step { let name, text, title: String; let rows: [String]; let tap: Int; var switches = false, popup = false, taps = 1 }
    let steps: [Step]

    static let debugging = [
        Step(name: "Tap Build number 7 times", text: "Settings → About phone → Software information", title: "Software information",
             rows: ["One UI version", "Android version", "Build number"], tap: 2, taps: 7),
        Step(name: "Turn on USB debugging", text: "Settings → Developer options, at the very bottom", title: "Developer options",
             rows: ["Stay awake", "USB debugging", "Wireless debugging"], tap: 1, switches: true),
        Step(name: "Plug in and tap Allow", text: "Tick “Always allow” so it asks only once", title: "Allow USB debugging?",
             rows: ["Always allow from this computer"], tap: 0, popup: true),
    ]
    static let tethering = [
        Step(name: "Open Connections", text: "Plug in the phone, then open Settings", title: "Settings",
             rows: ["Connections", "Connected devices", "Display", "Battery"], tap: 0),
        Step(name: "Open Tethering", text: "Mobile Hotspot and Tethering", title: "Connections",
             rows: ["Wi-Fi", "Bluetooth", "Mobile networks", "Mobile Hotspot and Tethering"], tap: 3),
        Step(name: "Turn on USB tethering", text: "Duodot connects by itself after this", title: "Mobile Hotspot and Tethering",
             rows: ["Mobile Hotspot", "Bluetooth tethering", "USB tethering"], tap: 2, switches: true),
    ]

    var body: some View {
        HStack(alignment: .top, spacing: Space.s24) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                VStack(spacing: Space.s12) {
                    phone(step)
                    HStack(alignment: .top, spacing: Space.s8) {
                        Text("\(i + 1)").font(.text(TextSize.footnote, .bold)).foregroundStyle(Palette.background)
                            .frame(width: IconSize.lg, height: IconSize.lg).background(Palette.text, in: Circle())
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(step.name).font(.text(TextSize.callout, .semibold))
                            Text(step.text).font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 170, alignment: .leading)
                }
            }
        }
    }

    // Drawn phone screen: illustration geometry (frame, notch, mini switch) is not on the scale.
    private func phone(_ step: Step) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule().fill(Palette.borderStrong).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity).padding(.top, Space.s8)
            if step.popup { popup(step) } else { list(step) }
        }
        .frame(width: 150, height: 210)
        .background(Palette.background, in: RoundedRectangle(cornerRadius: Hero.phoneCorner))
        .overlay(RoundedRectangle(cornerRadius: Hero.phoneCorner).stroke(Palette.borderStrong, lineWidth: 1.5))
        .accessibilityHidden(true)  // the text under it says the same
    }

    private func list(_ step: Step) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(step.title).font(.text(TextSize.callout, .bold)).lineLimit(2)
                .padding(.horizontal, Space.s12).padding(.top, Space.s12).padding(.bottom, Space.s8)
            ForEach(Array(step.rows.enumerated()), id: \.offset) { j, row in
                let tap = step.tap == j
                HStack(spacing: Space.s8) {
                    Text(row).font(.text(TextSize.caption, tap ? .semibold : .regular))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if step.switches { SwitchShape(on: tap, width: 26, height: 15) }
                    if tap && step.taps > 1 {
                        Text("×\(step.taps)").font(.text(TextSize.caption, .bold)).foregroundStyle(Palette.background)
                            .padding(.horizontal, Space.s4).padding(.vertical, Space.s2)
                            .background(Palette.accent, in: Capsule())
                    }
                }
                .padding(.horizontal, Space.s12).padding(.vertical, Space.s8)
                .background(tap ? Palette.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(tap ? Palette.accent : Color.clear, lineWidth: 1.5))
                .padding(.horizontal, Space.s8)
            }
            Spacer(minLength: 0)
        }
    }

    /// Android's question, as a card at the bottom of a dimmed screen like on the phone.
    private func popup(_ step: Step) -> some View {
        VStack(alignment: .leading, spacing: Space.s12) {
            Text(step.title).font(.text(TextSize.callout, .bold))
            HStack(alignment: .top, spacing: Space.s4) {
                Image(systemName: "checkmark.square.fill").font(.system(size: IconSize.sm)).foregroundStyle(Palette.accent)
                Text(step.rows[0]).font(.text(TextSize.caption))
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s4) {
                Text("Cancel").font(.text(TextSize.caption)).foregroundStyle(Palette.textTertiary).frame(maxWidth: .infinity)
                Text("Allow").font(.text(TextSize.caption, .bold)).foregroundStyle(Palette.background)
                    .frame(maxWidth: .infinity).padding(.vertical, Space.s4)
                    .background(Palette.accent, in: Capsule())
            }
        }
        .padding(Space.s12)
        .background(Palette.background, in: RoundedRectangle(cornerRadius: Radius.lg))
        .padding(Space.s8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Palette.fill, in: UnevenRoundedRectangle(bottomLeadingRadius: Hero.phoneCorner, bottomTrailingRadius: Hero.phoneCorner))
        .padding(.top, Space.s8)
    }
}

#if !PREVIEW
@main
struct DuodotApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        // Opening the app shows the panel as a small window; the menu bar icon stays too.
        Window("Duodot", id: "main") {
            MainWindow(status: model.status, error: model.error, autoTether: $model.autoTether, openAtLogin: $model.openAtLogin, loginNeedsApproval: model.loginNeedsApproval, sounds: $model.sounds, needsApproval: model.needsApproval, showGuide: model.showGuide, debuggingOff: model.debuggingOff, toggle: model.toggle, allow: model.allow)
                .frame(minWidth: 900, minHeight: 660)
                .onAppear {
                    // First launch: open at login by default, so Duodot is there waiting for the phone.
                    if !UserDefaults.standard.bool(forKey: "loginItemSet") {
                        UserDefaults.standard.set(true, forKey: "loginItemSet")
                        model.openAtLogin = true
                    }
                    // Duodot is light only: without this, Dark mode paints sheet frames and borders dark.
                    NSApp.appearance = NSAppearance(named: .aqua)
                    NSApp.setActivationPolicy(.regular)  // Dock icon while the window is open
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }  // back to menu bar only
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            Panel(status: model.status, error: model.error, toggle: model.toggle, allow: model.allow) { NSApplication.shared.terminate(nil) }
        } label: {
            Image(systemName: model.status.connected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
        }
        .menuBarExtraStyle(.window)
    }
}
#endif

/// A drawn on/off switch. The native one can't be drawn by ImageRenderer (screenshots show a 🚫 box).
struct SwitchShape: View {
    let on: Bool
    var enabled = true
    var width: CGFloat = 36
    var height: CGFloat = 20

    var body: some View {
        Capsule().fill(on ? (enabled ? Palette.accent : Palette.idle) : Palette.borderStrong)
            .frame(width: width, height: height)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(Palette.background).padding(Space.s2)
            }
    }
}

struct DrawnSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.snappy) { configuration.isOn.toggle() } } label: {
            HStack(spacing: Space.s12) {
                configuration.label.foregroundStyle(enabled ? Palette.text : Palette.textTertiary)
                SwitchShape(on: configuration.isOn, enabled: enabled)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.duodot)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// Antenna in a soft circle: grey with a slash until connected, then green.
struct StatusMark: View {
    let connected: Bool
    var connecting = false
    let compact: Bool

    var body: some View {
        ZStack {
            Circle().fill(connected || connecting ? Palette.accentSoft : Palette.fill)
                .frame(width: compact ? Hero.circleCompact : Hero.circle,
                       height: compact ? Hero.circleCompact : Hero.circle)
            antenna
                .font(.system(size: compact ? Hero.glyphCompact : Hero.glyph, weight: .medium))
                .foregroundStyle(connected || connecting ? Palette.accent : Palette.idle)
        }
        .accessibilityHidden(true)  // the title under it says the state
    }

    /// Connecting: the waves fill in one after another (macOS 14+; a still antenna before that).
    @ViewBuilder private var antenna: some View {
        let image = Image(systemName: connected || connecting ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
        if #available(macOS 14, *) {
            image.symbolEffect(.variableColor.iterative, options: .repeating, isActive: connecting)
        } else {
            image
        }
    }
}

/// "1.2 GB": decimal units, the way phone plans count data.
func bytes(_ n: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .decimal
    f.allowsNonnumericFormatting = false  // "0 bytes", not "Zero KB"
    return f.string(fromByteCount: n)
}

/// A white panel with a hairline border: the usage panels on the Internet page.
struct UsagePanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s12) { content }
            .padding(Space.s20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.background, in: RoundedRectangle(cornerRadius: Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Palette.border, lineWidth: 1))
            .accessibilityElement(children: .contain)
    }
}

/// Download and upload as one bar, with a legend under it.
struct SplitBar: View {
    let down: Int64
    let up: Int64

    var body: some View {
        let total = max(down + up, 1)
        VStack(alignment: .leading, spacing: Space.s8) {
            GeometryReader { geo in
                HStack(spacing: Space.s2) {
                    Capsule().fill(Palette.accent)
                        .frame(width: max(Space.s4, geo.size.width * CGFloat(down) / CGFloat(total)))
                    Capsule().fill(Palette.accentMuted)
                }
            }
            .frame(height: Space.s8)
            HStack(spacing: Space.s16) {
                legend(Palette.accent, "Download", down)
                legend(Palette.accentMuted, "Upload", up)
            }
        }
    }

    private func legend(_ color: Color, _ name: String, _ n: Int64) -> some View {
        HStack(spacing: Space.s4) {
            Circle().fill(color).frame(width: Space.s8, height: Space.s8)
            Text(name).foregroundStyle(Palette.textTertiary)
            Text(bytes(n)).foregroundStyle(Palette.textSecondary)
        }
        .font(.text(TextSize.footnote))
        .accessibilityElement(children: .combine)
    }
}

/// This connection: the total in big type, a live "connected for" pill, the download / upload bar.
struct SessionPanel: View {
    let status: Status

    var body: some View {
        UsagePanel {
            HStack {
                Text("This connection").font(.text(TextSize.footnote)).foregroundStyle(Palette.textTertiary)
                Spacer()
                if let since = status.since {
                    // Re-rendered by the 2-second status refresh.
                    let running = Duration.seconds(max(0, Date().timeIntervalSince(since)))
                        .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
                    HStack(spacing: Space.s4) {
                        Circle().fill(Palette.accent).frame(width: Space.s8, height: Space.s8)
                            .shadow(color: Palette.accentGlow, radius: Space.s4)
                        Text(running).font(.text(TextSize.footnote, .medium)).foregroundStyle(Palette.accent)
                    }
                    .padding(.horizontal, Space.s8).frame(height: Control.sm / 1.4)
                    .background(Palette.accentSoft, in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Connected for \(running)")
                }
            }
            .frame(height: IconSize.xl)
            Text(bytes(status.sessionIn + status.sessionOut)).font(.text(TextSize.display, .bold))
                .accessibilityLabel("\(bytes(status.sessionIn + status.sessionOut)) used")
            Spacer(minLength: 0)
            SplitBar(down: status.sessionIn, up: status.sessionOut)
        }
    }
}

/// One month's data with "‹ December 2026 ›" and six months of bars to pick from.
/// Opens on the current month.
struct MonthPanel: View {
    let months: [String: (down: Int64, up: Int64)]
    @State private var offset: Int  // 0 = this month, -1 = last month, …

    init(months: [String: (down: Int64, up: Int64)], offset: Int = 0) {
        self.months = months
        _offset = State(initialValue: offset)
    }

    private func date(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .month, value: offset, to: Date()) ?? Date()
    }
    private func key(_ offset: Int) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: date(offset))
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }
    private func total(_ offset: Int) -> Int64 {
        let m = months[key(offset)] ?? (0, 0)
        return m.down + m.up
    }
    // Keys sort as dates, so the oldest recorded month bounds the back arrow.
    private var canGoBack: Bool { months.keys.contains { $0 < key(offset) } }
    // Six bars ending at this month, or at the picked month once it is older.
    private var bars: [Int] { let end = min(0, offset + 5); return Array((end - 5)...end) }

    var body: some View {
        let m = months[key(offset)] ?? (0, 0)
        UsagePanel {
            HStack(spacing: Space.s4) {
                Text(date(offset).formatted(.dateTime.month(.wide).year()))
                    .font(.text(TextSize.footnote, .medium)).foregroundStyle(Palette.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                arrow("chevron.left", "Previous month", enabled: canGoBack) { offset -= 1 }
                arrow("chevron.right", "Next month", enabled: offset < 0) { offset += 1 }
            }
            .frame(height: IconSize.xl)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Space.s8) {
                    Text(bytes(m.down + m.up)).font(.text(TextSize.display, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityLabel("\(bytes(m.down + m.up)) used")
                    Text("↓ \(bytes(m.down))   ↑ \(bytes(m.up))").lineLimit(1).minimumScaleFactor(0.6)
                        .font(.text(TextSize.footnote)).foregroundStyle(Palette.textTertiary)
                        .accessibilityLabel("\(bytes(m.down)) downloaded, \(bytes(m.up)) uploaded")
                }
                Spacer(minLength: Space.s16)
                chart
            }
        }
    }

    private var chart: some View {
        let peak = max(bars.map(total).max() ?? 0, 1)
        return HStack(alignment: .bottom, spacing: Space.s8) {
            ForEach(bars, id: \.self) { o in
                Button { offset = o } label: {
                    VStack(spacing: Space.s4) {
                        RoundedRectangle(cornerRadius: Radius.sm)
                            .fill(o == offset ? Palette.accent : Palette.fill)
                            .frame(width: Chart.barWidth,
                                   height: max(Space.s4, Chart.height * CGFloat(total(o)) / CGFloat(peak)))
                            .frame(height: Chart.height, alignment: .bottom)
                        Text(date(o).formatted(.dateTime.month(.narrow))).fixedSize()
                            .font(.text(TextSize.caption, o == offset ? .semibold : .regular))
                            .foregroundStyle(o == offset ? Palette.text : Palette.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.duodot)
                .disabled(o > 0)
                .accessibilityLabel("\(date(o).formatted(.dateTime.month(.wide).year())), \(bytes(total(o)))")
                .accessibilityAddTraits(o == offset ? .isSelected : [])
            }
        }
    }

    private func arrow(_ icon: String, _ name: String, enabled: Bool, _ step: @escaping () -> Void) -> some View {
        Button(action: step) {
            Image(systemName: icon).font(.system(size: IconSize.sm, weight: .semibold))
                .foregroundStyle(enabled ? Palette.textSecondary : Palette.border)
                .frame(width: IconSize.xl, height: IconSize.xl)
                .contentShape(Rectangle())
        }
        .buttonStyle(.duodot)
        .disabled(!enabled)
        .accessibilityLabel(name)
    }
}
