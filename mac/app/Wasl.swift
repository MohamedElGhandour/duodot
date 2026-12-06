// Wasl menu bar app: one status line, one on/off button.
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
    }
    return s
}

// Runs the bundled engine as root through the standard macOS password prompt.
func runEngine(_ command: String) {
    guard let engine = Bundle.main.path(forAuxiliaryExecutable: "wasl-engine") else { return }
    let quoted = "'" + engine.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let script = "do shell script \"\(quoted) \(command)\" with administrator privileges"
    var error: NSDictionary?
    NSAppleScript(source: script)?.executeAndReturnError(&error)
}

final class Model: ObservableObject {
    @Published var status = Status()
    private var timer: Timer?
    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() { status = readStatus() }
    func toggle() {
        let command = status.on ? "uninstall" : "install"
        DispatchQueue.global().async {
            runEngine(command)
            DispatchQueue.main.async { self.refresh() }
        }
    }
}

// The white card shown when the menu bar icon is clicked. Always light mode.
struct Panel: View {
    let status: Status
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
        VStack(spacing: 18) {
            HStack {
                Text("Wasl").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Quit", action: quit)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(white: 0.55))
            }

            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(tint.opacity(0.12)).frame(width: 64, height: 64)
                    Image(systemName: status.connected ? "cable.connector" : "cable.connector.slash")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(tint)
                }
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Color(white: 0.5))
            }

            Button(action: toggle) {
                Text(status.on ? "Turn off" : "Turn on")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(status.on ? Color.black : Color.white)
                    .background(status.on ? Color(white: 0.94) : Color.black,
                                in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(width: 280)
        .foregroundStyle(Color.black)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }
}

#if !PREVIEW
@main
struct WaslApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        MenuBarExtra {
            Panel(status: model.status, toggle: model.toggle) { NSApplication.shared.terminate(nil) }
        } label: {
            Image(systemName: model.status.connected ? "cable.connector" : "cable.connector.slash")
        }
        .menuBarExtraStyle(.window)
    }
}
#endif
