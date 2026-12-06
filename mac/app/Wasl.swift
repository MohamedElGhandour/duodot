// Wasl Mac app: a main window (sidebar + status) and a menu bar panel.
// The engine (wasl, Rust) runs as a root LaunchDaemon; this app only reads its
// status socket and installs/removes the daemon through the macOS admin prompt.
import SwiftUI
import Foundation

let socketPath = "/var/run/wasl.sock"
let plistPath = "/Library/LaunchDaemons/app.wasl.core.plist"

struct Status {
    var on = false          // daemon installed
    var connected = false
    var address = ""
    var gateway = ""
    var device = ""
}

// Reads one status line: "state=connected\taddress=…\t…".
func readStatus() -> Status {
    var s = Status(on: FileManager.default.fileExists(atPath: plistPath))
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
        if kv[0] == "device" && kv[1] != "-" { s.device = kv[1] }
    }
    return s
}

// Runs the bundled engine as root through the standard macOS password prompt.
// osascript, not NSAppleScript: this runs off the main thread, where
// NSAppleScript is unsafe and failed silently. Returns an error message or nil.
func runEngine(_ command: String) -> String? {
    guard let engine = Bundle.main.path(forAuxiliaryExecutable: "wasl-engine") else {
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

// Turns on USB tethering on every authorized phone that has it off.
// Returns true if a phone is plugged in but hasn't approved this Mac for USB debugging.
func startTethering() -> Bool {
    var needsApproval = false
    for line in adb(["devices"]).split(separator: "\n").dropFirst() {
        let cols = line.split(separator: "\t")
        guard cols.count == 2 else { continue }
        if cols[1] == "unauthorized" { needsApproval = true; continue }
        guard cols[1] == "device" else { continue }
        let serial = String(cols[0])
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
    private var lastTry = Date.distantPast
    private var waitingSince: Date?
    // Backup: show how to turn on tethering by hand when Wasl can't do it.
    var showGuide: Bool {
        guard status.on, !status.connected else { return false }
        if !autoTether || adbPath == nil || needsApproval { return true }
        return Date().timeIntervalSince(waitingSince ?? Date()) > 15 // auto-start didn't work
    }
    private let adbQueue = DispatchQueue(label: "wasl.adb")
    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        status = readStatus()
        // On, phone not tethering yet: ask it to start. At most every 10 s so a phone
        // that refuses (or a user who just turned it off) isn't hammered.
        if status.connected || !status.on { needsApproval = false; waitingSince = nil }
        else if waitingSince == nil { waitingSince = Date() }
        guard autoTether, adbPath != nil, status.on, !status.connected,
              Date().timeIntervalSince(lastTry) > 10 else { return }
        lastTry = Date()
        adbQueue.async {
            let approval = startTethering()
            DispatchQueue.main.async { self.needsApproval = approval }
        }
    }
    func toggle() {
        let command = status.on ? "uninstall" : "install"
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
struct Panel: View {
    let status: Status
    var error = ""
    let toggle: () -> Void
    let quit: () -> Void

    private var title: String {
        !status.on ? "Off" : status.connected ? "Connected" : "Waiting for phone"
    }
    private var detail: String {
        if !status.on { return "Turn on to use your phone's internet" }
        if status.connected { return status.address.isEmpty ? "Online through your phone" : status.address }
        return "Turn on USB tethering on your phone"
    }
    private var tint: Color {
        status.connected ? Color(red: 0.13, green: 0.70, blue: 0.40) : Color(white: 0.75)
    }

    var body: some View {
        VStack(spacing: 26) {
            HStack {
                Text("Wasl").font(.system(size: 18, weight: .semibold))
                Spacer()
                Button("Quit", action: quit)
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(white: 0.55))
            }

            VStack(spacing: 12) {
                ZStack {
                    Circle().fill(tint.opacity(0.12)).frame(width: 96, height: 96)
                    Image(systemName: status.connected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 42, weight: .medium))
                        .foregroundStyle(tint)
                }
                Text(title).font(.system(size: 24, weight: .semibold))
                Text(detail).font(.system(size: 14)).foregroundStyle(Color(white: 0.5))
                if !error.isEmpty {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.8, green: 0.2, blue: 0.2))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                }
            }

            Button(action: toggle) {
                Text(status.on ? "Turn off" : "Turn on")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(status.on ? Color.black : Color.white)
                    .background(status.on ? Color(white: 0.94) : Color.black,
                                in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
        }
        .padding(32)
        .frame(width: 380)
        .foregroundStyle(Color.black)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }
}

// The main window: a light sidebar with the features, and the Internet page.
struct MainWindow: View {
    let status: Status
    var error = ""
    @Binding var autoTether: Bool
    var needsApproval = false
    var showGuide = false
    let toggle: () -> Void

    private let features: [(String, String, Bool)] = [
        ("Internet", "antenna.radiowaves.left.and.right", true),
        ("Files", "folder", false),
        ("Camera", "camera", false),
        ("Screen", "iphone", false),
    ]
    private var tint: Color {
        status.connected ? Color(red: 0.13, green: 0.70, blue: 0.40) : Color(white: 0.75)
    }
    private var title: String {
        !status.on ? "Off" : status.connected ? "Connected" : "Waiting for phone"
    }
    private var detail: String {
        if !status.on { return "Turn on to use your phone's internet on this Mac" }
        if status.connected { return "Your Mac is online through your phone" }
        return "Plug in your phone with a cable"
    }

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Wasl").font(.system(size: 24, weight: .bold))
                    Text("وصل").font(.system(size: 15)).foregroundStyle(Color(white: 0.6))
                }
                .padding(.horizontal, 12).padding(.top, 44).padding(.bottom, 24)

                ForEach(features, id: \.0) { f in
                    HStack(spacing: 12) {
                        Image(systemName: f.1).font(.system(size: 15)).frame(width: 22)
                        Text(f.0).font(.system(size: 15, weight: f.2 ? .semibold : .regular))
                        Spacer()
                        if !f.2 {
                            Text("Soon").font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color(white: 0.94), in: Capsule())
                        }
                    }
                    .foregroundStyle(f.2 ? Color.black : Color(white: 0.6))
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(f.2 ? Color(white: 0.95) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                }
                Spacer()
            }
            .padding(16)
            .frame(width: 250)
            .background(Color.white)
            .overlay(alignment: .trailing) { Rectangle().fill(Color(white: 0.92)).frame(width: 1) }

            // Internet page
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 16) {
                    ZStack {
                        Circle().fill(tint.opacity(0.12)).frame(width: showGuide ? 96 : 160, height: showGuide ? 96 : 160)
                        Image(systemName: status.connected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                            .font(.system(size: showGuide ? 40 : 64, weight: .medium))
                            .foregroundStyle(tint)
                    }
                    Text(title).font(.system(size: 36, weight: .bold)).padding(.top, 8)
                    Text(detail).font(.system(size: 16)).foregroundStyle(Color(white: 0.5))
                    if !error.isEmpty {
                        Text(error).font(.system(size: 13))
                            .foregroundStyle(Color(red: 0.8, green: 0.2, blue: 0.2))
                            .multilineTextAlignment(.center).lineLimit(4).frame(maxWidth: 460)
                    }
                    Button(action: toggle) {
                        Text(status.on ? "Turn off" : "Turn on")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 240, height: 50)
                            .foregroundStyle(status.on ? Color.black : Color.white)
                            .background(status.on ? Color(white: 0.94) : Color.black, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12)

                    Toggle(isOn: $autoTether) {
                        Text("Turn on USB tethering on the phone for me")
                            .font(.system(size: 14))
                    }
                    .toggleStyle(.switch)
                    .tint(Color(red: 0.13, green: 0.70, blue: 0.40))
                    .disabled(adbPath == nil)
                    .padding(.top, 8)
                    if needsApproval {
                        Text("On your phone, tap Allow on “Allow USB debugging?” and tick Always allow")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(red: 0.85, green: 0.5, blue: 0.0))
                    }
                    if adbPath == nil {
                        Text("Needs adb (Android Studio or Homebrew)")
                            .font(.system(size: 12)).foregroundStyle(Color(white: 0.55))
                    }
                }
                Spacer()
                if showGuide {
                    TetherGuide().padding(.horizontal, 32).padding(.bottom, 28)
                }
                if status.connected {
                    HStack(spacing: 0) {
                        info("Phone", phoneName)
                        info("IP address", status.address.isEmpty ? "—" : status.address)
                        info("Gateway", status.gateway.isEmpty ? "—" : status.gateway)
                    }
                    .padding(.vertical, 20)
                    .background(Color(white: 0.975), in: RoundedRectangle(cornerRadius: 16))
                    .padding(32)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        }
        .foregroundStyle(Color.black)
        .environment(\.colorScheme, .light)
    }

    // "SAMSUNG SAMSUNG_Android (04e8:6864)" -> "Samsung phone"
    private var phoneName: String {
        guard let maker = status.device.split(separator: " ").first else { return "Connected" }
        return maker.prefix(1).uppercased() + maker.dropFirst().lowercased() + " phone"
    }

    private func info(_ label: String, _ value: String) -> some View {
        VStack(spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(Color(white: 0.55))
            Text(value).font(.system(size: 15, weight: .medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

// Backup when Wasl can't switch the phone itself: three drawn Samsung settings screens.
struct TetherGuide: View {
    private let steps: [(String, String, [String], Int)] = [
        ("Open Settings, tap Connections", "Settings",
         ["Connections", "Connected devices", "Display", "Battery"], 0),
        ("Tap Mobile Hotspot and Tethering", "Connections",
         ["Wi-Fi", "Bluetooth", "Mobile networks", "Mobile Hotspot and Tethering"], 3),
        ("Turn on USB tethering", "Mobile Hotspot and Tethering",
         ["Mobile Hotspot", "Bluetooth tethering", "USB tethering"], 2),
    ]
    private let green = Color(red: 0.13, green: 0.70, blue: 0.40)

    var body: some View {
        VStack(spacing: 14) {
            Text("Turn on USB tethering on your phone").font(.system(size: 16, weight: .semibold))
            HStack(alignment: .top, spacing: 28) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    VStack(spacing: 10) {
                        phone(title: step.1, rows: step.2, highlight: step.3, isToggle: i == 2)
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(i + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 20, height: 20).background(Color.black, in: Circle())
                            Text(step.0).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: 170, alignment: .leading)
                    }
                }
            }
            Text("Tip: make it automatic in Developer options → Default USB configuration → USB tethering")
                .font(.system(size: 12)).foregroundStyle(Color(white: 0.55))
        }
    }

    private func phone(title: String, rows: [String], highlight: Int, isToggle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule().fill(Color(white: 0.85)).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity).padding(.top, 8)
            Text(title).font(.system(size: 13, weight: .bold)).lineLimit(2)
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            ForEach(Array(rows.enumerated()), id: \.offset) { j, row in
                HStack(spacing: 6) {
                    Text(row).font(.system(size: 11, weight: j == highlight ? .semibold : .regular))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if isToggle {
                        Capsule().fill(j == highlight ? green : Color(white: 0.85))
                            .frame(width: 26, height: 15)
                            .overlay(alignment: j == highlight ? .trailing : .leading) {
                                Circle().fill(.white).frame(width: 11).padding(2)
                            }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(j == highlight ? green.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(j == highlight ? green : Color.clear, lineWidth: 1.5))
                .padding(.horizontal, 6)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 150, height: 210)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color(white: 0.82), lineWidth: 1.5))
    }
}

#if !PREVIEW
@main
struct WaslApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        // Opening the app shows the panel as a small window; the menu bar icon stays too.
        Window("Wasl", id: "main") {
            MainWindow(status: model.status, error: model.error, autoTether: $model.autoTether, needsApproval: model.needsApproval, showGuide: model.showGuide, toggle: model.toggle)
                .frame(minWidth: 900, minHeight: 600)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            Panel(status: model.status, error: model.error, toggle: model.toggle) { NSApplication.shared.terminate(nil) }
        } label: {
            Image(systemName: model.status.connected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
        }
        .menuBarExtraStyle(.window)
    }
}
#endif
