import CloudKit
import SwiftUI

@main
struct MagicWandPhone: App {
    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-MagicWandPreview") {
                RemotePreview()
            } else {
                PhoneRoot()
            }
            #else
            PhoneRoot()
            #endif
        }
    }
}

private struct PhoneRoot: View {
    @AppStorage("didFinishWelcome") private var didFinishWelcome = false
    @AppStorage("offerGestureGuide") private var offerGestureGuide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingSetup = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if didFinishWelcome {
                RemoteView()
            } else {
                NavigationStack {
                    WelcomeView { showingSetup = true }
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(isPresented: $showingSetup) {
                            SetupView {
                                offerGestureGuide = true
                                didFinishWelcome = true
                            }
                        }
                }
                .tint(.white)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: didFinishWelcome)
        .preferredColorScheme(.dark)
    }
}

private enum RemoteCover: String, Identifiable {
    case intro, setup, gestures, practice
    var id: String { rawValue }
}

struct RemoteView: View {
    @StateObject private var remote = PhoneRemote()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("offerGestureGuide") private var offerGestureGuide = false
    @State private var showingKeyboard = false
    @State private var cover: RemoteCover?

    private var input: PanelInput? {
        guard let mac = remote.connected else { return nil }
        return PanelInput(id: mac.id, send: remote.send,
                          finishMotion: remote.finishMotion, prepare: remote.noteInput)
    }

    var body: some View {
        RemotePanel(input: input, showingKeyboard: $showingKeyboard) {
            MoreControls(input: input, present: present)
            devicePicker
        } content: {
            if remote.connected == nil {
                ConnectionPrompt(remote: remote, setup: { present(.setup) },
                                 practice: { present(.practice) })
            }
        }
        .fullScreenCover(item: $cover) { destination in
            switch destination {
            case .intro:
                WelcomeView(replay: true) { cover = nil }
            case .gestures:
                GestureGuide()
            case .setup:
                NavigationStack {
                    SetupView(isHelp: true, connected: remote.connected != nil) {
                        if remote.connected == nil { remote.refresh() }
                        cover = nil
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { cover = nil }
                        }
                    }
                }
                .tint(.white)
            case .practice:
                PracticeView()
            }
        }
        .onAppear { remote.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { remote.start() }
            if phase == .background {
                showingKeyboard = false
                remote.stop()
            }
        }
        .onChange(of: remote.connected?.id) { _, connection in
            if connection != nil, offerGestureGuide, cover == nil { present(.gestures) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            remote.stop()
            if scenePhase == .active { remote.start() }
        }
    }

    private func present(_ destination: RemoteCover) {
        showingKeyboard = false
        if destination == .gestures { offerGestureGuide = false }
        cover = destination
    }

    private var devicePicker: some View {
        Menu {
            if remote.devices.isEmpty {
                Text("Open MagicWand on a nearby Mac")
                if remote.connected == nil {
                    Button("Refresh", action: remote.refresh)
                }
            }
            ForEach(remote.devices) { mac in
                Button {
                    if mac.id != remote.connected?.id { remote.connect(to: mac) }
                } label: {
                    Label(mac.name, systemImage: mac.id == remote.connected?.id ? "checkmark" : "desktopcomputer")
                }
            }
            if remote.connected != nil {
                Button("Disconnect", role: .destructive, action: remote.disconnect)
            }
        } label: {
            MacNameLabel(name: remote.connected?.name ?? "Choose a Mac")
        }
        .accessibilityIdentifier("remote.devices")
        .accessibilityHint("Shows nearby Macs")
    }
}

private struct MacNameLabel: View {
    let name: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "desktopcomputer")
            Text(name)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            Image(systemName: "chevron.down")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: 420, minHeight: 52)
        .toolbarSurface()
        .frame(maxWidth: .infinity)
    }
}

private struct MoreControls: View {
    let input: PanelInput?
    let present: (RemoteCover) -> Void
    @AppStorage("pointerAcceleration") private var accelerated = true

    var body: some View {
        Menu {
            Button {
                if input?.send(.click(secondary: true)) == true {
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                }
            } label: {
                Label("Right Click", systemImage: "cursorarrow.click.2")
            }
            .disabled(input == nil)
            Toggle(isOn: $accelerated) {
                Label("Pointer Acceleration", systemImage: "speedometer")
            }
            Divider()
            Button { present(.gestures) } label: {
                Label("Gesture Guide", systemImage: "hand.draw")
            }
            .accessibilityIdentifier("remote.guide")
            Button { present(.setup) } label: {
                Label("Mac Setup", systemImage: "desktopcomputer")
            }
            .accessibilityIdentifier("remote.setup")
            Button { present(.intro) } label: {
                Label("Replay Intro", systemImage: "arrow.counterclockwise")
            }
            .accessibilityIdentifier("remote.intro")
        } label: {
            Image(systemName: "ellipsis")
                .font(.title2.weight(.semibold))
                .frame(width: 52, height: 52)
                .toolbarSurface()
        }
        .accessibilityLabel("More controls")
        .accessibilityIdentifier("remote.more")
    }
}

#if targetEnvironment(simulator)
/// A local fixture for layout tests. No PhoneRemote, CloudKit, peer or network session exists.
private struct RemotePreview: View {
    @State private var showingKeyboard = false
    private let sink = PanelInput(id: "preview", send: { _ in true })

    var body: some View {
        RemotePanel(input: sink, showingKeyboard: $showingKeyboard) {
            MoreControls(input: sink, present: { _ in })
            MacNameLabel(name: "Demo Mac")
        } content: {
            EmptyView()
        }
    }
}
#endif
