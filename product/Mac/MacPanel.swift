import ServiceManagement
import SwiftUI

/// Keep the monochrome menu mark legible on any wallpaper. A small dot in
/// the empty corner means a phone has completed the authenticated handshake.
@MainActor
enum MacMenuIcon {
    static let idle = NSImage(named: "WandMark")
    static let connected: NSImage? = {
        guard let idle else { return nil }
        let icon = NSImage(size: idle.size, flipped: false) { rect in
            idle.draw(in: rect)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: CGRect(x: rect.maxX - 5, y: 0.5, width: 4.5, height: 4.5)).fill()
            return true
        }
        icon.isTemplate = true
        return icon
    }()
}

/// The menu has one surface, anchored at the wand. It displays only a snapshot
/// of the receiver, never CloudKit credentials or the contents of input events.
struct MacPanel: View {
    enum Page { case welcome, status, help }
    enum Command {
        case getStarted, help, back, requestAccess, openAccess
        case setLogin(Bool), openLoginItems, refresh, togglePause, disconnect, quit
    }

    let page: Page
    let state: MacReceiver.State
    let macName: String
    let requested: Bool
    let login: SMAppService.Status
    let loginError: String?
    let send: (Command) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if page == .help {
                help
            } else {
                artwork
                VStack(alignment: .leading, spacing: 13) {
                    if page == .welcome {
                        introduction
                    } else {
                        controls
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 15)
                Divider()
                footer
            }
        }
        .frame(width: 314)
        .padding(12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var artwork: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if page == .welcome {
                    Text("MagicWand")
                        .font(.system(size: 26, weight: .semibold))
                        .tracking(-0.9)
                        .accessibilityAddTraits(.isHeader)
                    caption("Use your iPhone or iPad as a trackpad and keyboard.")
                } else {
                    statusTitle
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18)
            .padding(.vertical, 17)

            Image(nsImage: Self.wand)
                .resizable()
                .scaledToFit()
                .frame(width: 116, height: 116)
                .padding(.trailing, 4)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 134)
        .foregroundStyle(.white)
        .background(.black, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.1))
        }
        .accessibilityElement(children: .combine)
    }

    private static let wand = NSImage(named: "FoldedWand") ?? NSImage(named: "WandMark") ?? NSImage()

    @ViewBuilder private var statusTitle: some View {
        switch state {
        case .needsAccessibility:
            eyebrow("Mac setup", color: .orange)
            headline("Accessibility")
            caption("Allow MagicWand to move the pointer, click and type.")
        case .starting, .checkingAccount:
            eyebrow("Mac setup")
            headline(state == .starting ? "Starting…" : "Getting ready")
            caption("Allow Local Network access if your Mac asks.")
        case .available:
            eyebrow("Ready to connect", color: .mint)
            headline(macName)
            caption("Choose this Mac on your iPhone or iPad.")
        case .connected(let phone):
            eyebrow("Connected", color: .mint)
            headline(phone)
            Label("Encrypted session", systemImage: "lock.fill")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.75))
        case .paused:
            eyebrow("MagicWand")
            headline("Paused")
            caption("This Mac stays hidden until you resume.")
        case .sessionInactive:
            eyebrow("MagicWand")
            headline("Inactive")
            caption("Return to this Mac account to allow connections.")
        case .unavailable:
            eyebrow("Connection issue", color: .orange)
            headline("Unavailable")
            caption("This Mac can’t accept connections right now.")
        }
    }

    private func eyebrow(_ title: String, color: Color = Color(white: 0.72)) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color)
        }
        .padding(.bottom, 1)
    }

    private func headline(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 21, weight: .semibold))
            .tracking(-0.45)
            .lineLimit(2)
            .minimumScaleFactor(0.78)
            .truncationMode(.middle)
            .help(text)
            .accessibilityAddTraits(.isHeader)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(.white.opacity(0.75))
            .lineSpacing(1)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var introduction: some View {
        note("menubar.rectangle", "Find the wand in your menu bar",
             "Click it to see who’s connected or pause remote control.")
        note("lock.shield", "Your devices only",
             "Sign in to the same Apple Account on both devices. Input stays encrypted on the local connection.")
        primary("Get Started", command: .getStarted)
    }

    @ViewBuilder private var controls: some View {
        switch state {
        case .needsAccessibility:
            note("accessibility", "In System Settings",
                 "Choose Privacy & Security → Accessibility, then turn on MagicWand. If it’s missing, click + and select the app.")
            primary(requested ? "Open Accessibility Settings" : "Allow Accessibility",
                    command: requested ? .openAccess : .requestAccess)
        case .starting, .checkingAccount:
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("Checking your Apple Account…").foregroundStyle(.secondary)
            }
        case .available:
            HStack(spacing: 12) {
                smallAction("Pause", icon: "pause.fill", command: .togglePause)
                    .help("Hide this Mac and stop accepting connections until you resume")
                smallAction("Refresh", icon: "arrow.clockwise", command: .refresh)
                    .help("Check iCloud and start advertising this Mac again")
            }
        case .connected:
            HStack(spacing: 12) {
                smallAction("Pause", icon: "pause.fill", command: .togglePause)
                    .help("Disconnect and hide this Mac until you resume")
                smallAction("Disconnect", icon: "xmark", command: .disconnect)
                    .help("End the current session and allow a new connection")
            }
        case .paused:
            primary("Resume", command: .togglePause)
        case .unavailable(let reason):
            Text(reason)
                .foregroundStyle(.secondary)
                .lineLimit(5)
                .help(reason)
                .textSelection(.enabled)
            primary("Try Again", command: .refresh)
        case .sessionInactive:
            EmptyView()
        }
        if state != .needsAccessibility {
            loginItem
        }
    }

    @ViewBuilder private var loginItem: some View {
        if login == .requiresApproval {
            Button { send(.openLoginItems) } label: {
                Label("Approve in Login Items", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.link)
        } else {
            Toggle(isOn: Binding(get: { login == .enabled }, set: { send(.setLogin($0)) })) {
                Label("Open at Login", systemImage: "power")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Start MagicWand in the menu bar when you log in to this Mac")
        }
        if let loginError {
            Text(loginError).foregroundStyle(.secondary).font(.callout)
        }
    }

    private var footer: some View {
        HStack {
            Button { send(.help) } label: {
                Label("Setup & Help", systemImage: "questionmark.circle")
            }
            Spacer()
            Button("Quit MagicWand") { send(.quit) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .tint(.secondary)
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 3)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Setup & Help")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { send(.back) }
                    .keyboardShortcut(.defaultAction)
            }
            note("icloud", "Use the same Apple Account",
                 "MagicWand checks iCloud on both devices. You don’t need a pairing code.")
            note("accessibility", "Allow Accessibility",
                 "On your Mac, open System Settings → Privacy & Security → Accessibility and turn on MagicWand.")
            note("wifi", "Connect on the same network",
                 "Allow Local Network access on both devices. Choose this Mac in MagicWand on your iPhone or iPad. Bluetooth is optional.")
            note("pause.circle", "Stop remote control",
                 "A dot by the wand means a device is connected. Disconnect ends that session. Pause hides this Mac until you resume.")
            Divider()
            HStack(spacing: 16) {
                Link("Support", destination: URL(string: "https://magic-wand.monkhai.dev/support/")!)
                Link("Privacy", destination: URL(string: "https://magic-wand.monkhai.dev/privacy/")!)
                Spacer()
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("MagicWand \(version)").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
        .padding(8)
    }

    private func note(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .frame(width: 22, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func primary(_ text: String, command: Command) -> some View {
        Button { send(command) } label: {
            Text(text).fontWeight(.semibold)
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(Capsule())
        }
        .buttonStyle(PanelActionStyle(prominent: true))
    }

    private func smallAction(_ title: String, icon: String, command: Command) -> some View {
        Button { send(command) } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Capsule())
        }
        .buttonStyle(PanelActionStyle(prominent: false))
    }
}

private struct PanelActionStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color(nsColor: .windowBackgroundColor) : .primary)
            .background(.primary.opacity(prominent ? 1 : (hovering ? 0.14 : 0.07)), in: Capsule())
            .opacity(configuration.isPressed ? 0.56 : (prominent && hovering ? 0.85 : 1))
            .onHover { hovering = $0 }
    }
}

extension MacReceiver.State {
    var menuDescription: String {
        switch self {
        case .starting: "Starting"
        case .needsAccessibility: "Accessibility required"
        case .checkingAccount: "Checking iCloud"
        case .available: "Ready to connect"
        case .connected(let phone): "Connected to \(phone)"
        case .paused: "Paused"
        case .sessionInactive: "Mac session inactive"
        case .unavailable: "Unavailable"
        }
    }
}

#Preview("Ready") {
    MacPanel(page: .status, state: .available, macName: "Demo Mac",
             requested: true, login: .enabled, loginError: nil, send: { _ in })
}

#Preview("First launch") {
    MacPanel(page: .welcome, state: .needsAccessibility, macName: "Demo Mac",
             requested: false, login: .notRegistered, loginError: nil, send: { _ in })
}
