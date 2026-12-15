import SwiftUI

extension PhoneRemote {
    func refresh() {
        stop()
        start()
    }
}

struct ConnectionPrompt: View {
    @ObservedObject var remote: PhoneRemote
    let setup: () -> Void
    let practice: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 14) {
                    switch remote.state {
                    case .choosing where remote.devices.isEmpty, .searching:
                        waiting
                    case .choosing:
                        picker
                    case .checkingAccount:
                        connecting("Checking iCloud…")
                    case let .connecting(mac):
                        connecting("Connecting to \(mac)…")
                    case let .failed(failure):
                        recovery(failure)
                    case .connected:
                        EmptyView()
                    }
                }
                .padding(18)
                .frame(maxWidth: 360, minHeight: geo.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .multilineTextAlignment(.center)
        .buttonBorderShape(.capsule)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var waiting: some View {
        Group {
            symbol("desktopcomputer")
            Text("Looking for Macs…")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Open MagicWand on your Mac and check for “Ready to connect” in the menu bar. Keep both devices on the same Wi-Fi network.")
                .foregroundStyle(.secondary)
                .font(.callout)
            Button("Mac Setup", action: setup)
                .accessibilityIdentifier("discovery.setup")
            Button("Try the Controls", action: practice)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityIdentifier("discovery.practice")
        }
    }

    @ViewBuilder private var picker: some View {
        symbol("desktopcomputer")
        if let mac = remote.devices.first, remote.devices.count == 1 {
            Text(mac.name)
                .font(.title3.weight(.semibold))
                .lineLimit(3)
            Button("Connect") { remote.connect(to: mac) }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .accessibilityIdentifier("discovery.connect")
        } else {
            Text("Choose a Mac").font(.title3.weight(.semibold))
            ForEach(remote.devices) { mac in
                Button(mac.name) { remote.connect(to: mac) }
            }
        }
        Text("MagicWand checks that both devices use the same Apple Account before connecting.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    @ViewBuilder private func connecting(_ label: String) -> some View {
        ProgressView()
        Text(label).font(.callout)
        Button("Cancel", action: remote.disconnect)
    }

    @ViewBuilder private func recovery(_ failure: PhoneRemote.Failure) -> some View {
        symbol(failure == .localNetworkDenied ? "wifi.exclamationmark" : "desktopcomputer.trianglebadge.exclamationmark")
        Text(failure.title).font(.title3.weight(.semibold))
        Text(failure.detail).font(.callout).foregroundStyle(.secondary)
        if failure == .localNetworkDenied {
            Button("Open Settings") {
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            }
            .accessibilityIdentifier("discovery.settings")
        } else if let mac = remote.retryTarget {
            Button("Try Again") { remote.connect(to: mac) }
        } else {
            Button("Refresh", action: remote.refresh)
        }
        Button("Mac Setup", action: setup)
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .accessibilityIdentifier("discovery.setup")
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 42, weight: .light))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

private extension PhoneRemote.Failure {
    var title: String {
        switch self {
        case .localNetworkDenied: "Allow Local Network access"
        case .browsing: "Can’t look for Macs"
        case .account: "Check iCloud"
        case .timedOut: "Your Mac didn’t respond"
        case .unverified: "Can’t verify this Mac"
        case .connectionFailed: "Can’t reach this Mac"
        case .connectionLost: "Connection lost"
        case .unavailable: "Mac unavailable"
        case .versionMismatch: "Update MagicWand"
        case let .disconnected(mac): "Disconnected from \(mac)"
        }
    }

    var detail: String {
        switch self {
        case .localNetworkDenied:
            "In Settings, turn on Local Network for MagicWand so it can find and connect to your Mac."
        case .browsing:
            "Check Wi-Fi and Local Network access in Settings, then refresh."
        case let .account(reason):
            reason
        case .unverified:
            "Make sure both devices are signed in to iCloud with the same Apple Account."
        case .timedOut, .connectionFailed, .connectionLost:
            "Wake your Mac and check that both devices are on the same Wi-Fi network."
        case .unavailable, .disconnected:
            "Check the MagicWand menu on your Mac. If it’s paused, choose Resume."
        case .versionMismatch:
            "These versions can’t connect. Install the latest MagicWand on both devices."
        }
    }
}
