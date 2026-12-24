// adb: Google's tool for talking to a phone with USB debugging on. Finds it on the Mac, or installs it.
import SwiftUI

/// Where Duodot puts its own copy, for this user only.
let adbFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appending(path: "Duodot/platform-tools")

/// Looked up each time, so an adb installed while Duodot is open is found right away.
var adbPath: String? {
    [
        NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
        "/opt/homebrew/bin/adb",
        "/usr/local/bin/adb",
        adbFolder.path + "/adb",
    ].first { FileManager.default.isExecutableFile(atPath: $0) }
}

struct ADBError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Downloads Google's platform tools and keeps them only if Google signed them.
func installADB(from source: URL = URL(string: "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip")!,
                to target: URL = adbFolder) async throws {
    let (zip, response) = try await URLSession.shared.download(from: source)
    defer { try? FileManager.default.removeItem(at: zip) }
    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
        throw ADBError("Google’s download didn’t work (\(http.statusCode)). Try again later.")
    }
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appending(path: "duodot-adb-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: temp) }
    guard run("/usr/bin/ditto", ["-x", "-k", zip.path, temp.path]) else { throw ADBError("The download is damaged. Try again.") }
    let folder = temp.appending(path: "platform-tools")
    // EQHXZ8M8AV is Google LLC's Apple developer team.
    let google = "=anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
    guard run("/usr/bin/codesign", ["--verify", "--strict", "-R", google, folder.path + "/adb"]) else {
        throw ADBError("The download isn’t signed by Google, so Duodot didn’t install it.")
    }
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
    try fm.moveItem(at: folder, to: target)
}

private func run(_ tool: String, _ args: [String]) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

/// One row: adb is on this Mac, or a button that installs it.
struct ADBRow: View {
    @State var found = adbPath != nil
    @State private var installing = false
    @State private var error = ""

    var body: some View {
        HStack(alignment: .top, spacing: Space.s12) {
            Image(systemName: found ? "checkmark.circle.fill" : "arrow.down.circle")
                .font(.system(size: IconSize.md)).foregroundStyle(found ? Palette.accent : Palette.warning)
                .frame(width: IconSize.xl).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(found ? "This Mac is ready" : "One thing for your Mac: adb").font(.text(TextSize.callout, .semibold))
                if found {
                    Text("adb, Google’s tool for USB debugging, is installed.")
                        .font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary)
                } else {
                    Text("Google’s free tool that lets Duodot talk to the phone. 17 MB, [Google’s terms](https://developer.android.com/tools/releases/platform-tools) apply.")
                        .font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary).tint(Palette.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !error.isEmpty { Text(error).font(.text(TextSize.footnote)).foregroundStyle(Palette.danger) }
            }
            Spacer(minLength: 0)
            if !found {
                Button(action: install) {
                    Text(installing ? "Installing…" : error.isEmpty ? "Install" : "Try again")
                        .font(.text(TextSize.footnote, .semibold))
                        .padding(.horizontal, Space.s16).frame(height: Control.sm)
                        .foregroundStyle(Palette.background)
                        .background(installing ? Palette.idle : Palette.text, in: Capsule())
                }
                .buttonStyle(.duodot).disabled(installing)
            }
        }
    }

    private func install() {
        installing = true; error = ""
        Task.detached {
            var message = ""
            do { try await installADB() } catch { message = error.localizedDescription }
            await MainActor.run { [message] in
                installing = false; error = message; found = adbPath != nil
            }
        }
    }
}
