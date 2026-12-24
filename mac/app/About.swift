// About: what Duodot is, and where to report a problem, suggest an idea or rate it.
import SwiftUI

struct AboutPage: View {
    let status: Status
    private static let repo = "https://github.com/MohamedElGhandour/duodot"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"

    var body: some View {
        ScrollView {
            VStack(spacing: Space.s32) {
                VStack(spacing: Space.s8) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: Hero.circleCompact, height: Hero.circleCompact).accessibilityHidden(true)
                    Text("Duodot").font(.text(TextSize.display, .bold))
                    Text("Your Android phone’s internet and files on your Mac, over a cable")
                        .font(.text(TextSize.body)).foregroundStyle(Palette.textSecondary)
                    Text("Version \(Self.version)").font(.text(TextSize.footnote)).foregroundStyle(Palette.textTertiary)
                        .textSelection(.enabled)
                }

                group("Help make it better") {
                    row("ladybug", "Report a problem", "Opens a form with your Duodot and macOS versions filled in.", Self.report(phone: status.device.isEmpty ? "" : status.phoneName))
                    Divider()
                    row("lightbulb", "Suggest an idea", "Tell us what Duodot should do next.", Self.idea)
                    Divider()
                    row("star", "Rate Duodot", "Like it? Give it a star on GitHub, so others find it.", URL(string: Self.repo)!)
                }
                Text("You need a free GitHub account. Reports are public, so leave out private details.")
                    .font(.text(TextSize.footnote)).foregroundStyle(Palette.textTertiary)

                group("More") {
                    row("sparkles", "What’s new", "Every version and what changed.", URL(string: Self.repo + "/releases")!)
                    Divider()
                    row("lock.shield", "Report a security problem", "Privately, only the maker of Duodot sees it.", URL(string: Self.repo + "/security/advisories/new")!)
                    Divider()
                    row("globe", "Website", "Download link and answers to common questions.", URL(string: "https://mohamedelghandour.github.io/duodot/")!)
                }

                Text("Free and open source, MIT license. Made by Mohamed ElGhandour.\nThe engine is based on [muta](https://github.com/jost-s/macos-usb-tether-android) by Jost Schulte.")
                    .font(.text(TextSize.footnote)).foregroundStyle(Palette.textTertiary).tint(Palette.accent)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 560)
            .padding(Space.s48)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
    }

    /// A new GitHub issue with the facts filled in. Never the phone's serial number, IP addresses or logs.
    static func report(phone: String) -> URL {
        issue(title: "", body: """
        **What happened?**


        **What did you expect?**


        **How can we make it happen again?**
        1.

        ---
        Duodot \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        Phone: \(phone.isEmpty ? "(brand and model)" : phone + " (add the model)")
        This is public: please remove IP addresses and serial numbers from pictures and logs.
        """)
    }
    static let idea = issue(title: "Idea: ", body: "**What would you like Duodot to do?**\n\n\n**When would you use it?**\n")

    private static func issue(title: String, body: String) -> URL {
        var c = URLComponents(string: repo + "/issues/new")!
        c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
        return c.url!
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: Space.s8) {
            Text(title).font(.text(TextSize.footnote, .semibold)).foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, Space.s4)
            VStack(spacing: Space.s12) { content() }
                .padding(Space.s16)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Palette.border))
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: Space.s12) {
                Image(systemName: icon).font(.system(size: IconSize.md)).foregroundStyle(Palette.accent).frame(width: IconSize.xl)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(title).font(.text(TextSize.body, .medium))
                    Text(detail).font(.text(TextSize.footnote)).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: IconSize.sm)).foregroundStyle(Palette.textTertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.duodot)
        .accessibilityHint("Opens in your browser")
    }
}
