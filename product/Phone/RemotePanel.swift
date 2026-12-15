import SwiftUI

/// The live connection and local practice desk share the same keyboard, gestures
/// and control sizes. Only a verified session supplies a network-backed input.
struct PanelInput {
    let id: AnyHashable
    let send: (ControlMessage) -> Bool
    var finishMotion: () -> Void = {}
    var prepare: () -> Void = {}
}

struct RemotePanel<Header: View, Content: View>: View {
    let input: PanelInput?
    @Binding var showingKeyboard: Bool
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("pointerAcceleration") private var accelerated = true
    @State private var feedback = UIImpactFeedbackGenerator(style: .rigid)

    var body: some View {
        GeometryReader { geo in
            // The keyboard changes the available height even when the phone hasn't rotated.
            let landscape = verticalSizeClass == .compact
            let roomy = !landscape && geo.size.width >= 600
            let showsToolbar = !landscape || geo.size.height >= 200
            let controlSize = min(roomy ? 96 : 78, max(44, geo.size.height * (landscape ? 0.32 : 0.16)))
            let surface = RoundedRectangle(cornerRadius: controlSize * 0.36, style: .continuous)
            VStack(spacing: roomy ? 16 : 8) {
                if showsToolbar { toolbar.padding(.horizontal, 8) }
                if landscape {
                    HStack(spacing: 8) {
                        trackpad(surface)
                        controls(surface, size: controlSize, vertical: true)
                    }
                } else {
                    trackpad(surface)
                    controls(surface, size: controlSize, vertical: false)
                }
            }
            .frame(maxWidth: landscape ? 840 : .infinity)
            .padding(.horizontal, roomy ? 16 : 8)
            .padding(.vertical, roomy ? 16 : geo.size.height < 600 ? 4 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            RemoteKeyboard(isPresented: $showingKeyboard, send: { input?.send($0) == true })
                .frame(width: 0, height: 0)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(.white)
        .preferredColorScheme(.dark)
        .onChange(of: input?.id) { _, connection in
            showingKeyboard = false
            if connection != nil { feedback.prepare() }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            header
            Button { showingKeyboard.toggle() } label: {
                Image(systemName: showingKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.title2)
                    .frame(width: 52, height: 52)
                    .toolbarSurface()
            }
            .accessibilityLabel(showingKeyboard ? "Hide Keyboard" : "Show Keyboard")
            .accessibilityIdentifier("remote.keyboard")
            .disabled(input == nil)
            .opacity(input == nil ? 0.5 : 1)
        }
        .buttonStyle(.plain)
    }

    private func trackpad(_ surface: RoundedRectangle) -> some View {
        ZStack {
            content
            if let input {
                TouchSurface(accelerated: accelerated, send: { _ = input.send($0) },
                             finishMotion: input.finishMotion, prepare: input.prepare)
                    .id(input.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(surface)
        .padSurface(surface)
    }

    private func submit(_ action: ControlMessage) {
        guard input?.send(action) == true else { return }
        feedback.impactOccurred()
        feedback.prepare()
    }

    private func controls(_ surface: RoundedRectangle, size: CGFloat, vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        let iconSize = min(28, size * 0.4)
        return layout {
            Button { submit(.click(secondary: false)) } label: {
                Image(systemName: "cursorarrow.click")
                    .font(.system(size: iconSize, weight: .medium))
            }
            .accessibilityLabel("Click")
            .accessibilityIdentifier("remote.click")
            .accessibilityHint("Clicks at the Mac cursor. Tap twice to double-click.")
            .accessibilityAction(named: "Right Click") { submit(.click(secondary: true)) }
            .contextMenu {
                Button { submit(.click(secondary: true)) } label: {
                    Label("Right Click", systemImage: "cursorarrow.click.2")
                }
            }

            Image(systemName: "arrow.up.and.down")
                .font(.system(size: iconSize, weight: .medium))
                .opacity(input == nil ? 0.5 : 1)
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padSurface(surface)
                .overlay {
                    if let input {
                        TouchSurface(accelerated: false, send: { _ = input.send($0) },
                                     finishMotion: input.finishMotion, prepare: input.prepare,
                                     scrollOnly: true)
                            .id(input.id)
                            .clipShape(surface)
                            .contentShape(surface)
                    }
                }

            Button { submit(.key(.playPause)) } label: {
                Image(systemName: "playpause.fill")
                    .font(.system(size: iconSize * 0.9, weight: .medium))
            }
            .accessibilityLabel("Play or Pause")
            .accessibilityIdentifier("remote.playPause")
        }
        .frame(width: vertical ? size : nil, height: vertical ? nil : size)
        .buttonStyle(RemoteButtonStyle(surface: surface))
        .disabled(input == nil)
    }
}

private struct RemoteButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    let surface: RoundedRectangle

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? 1 : 0.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padSurface(surface)
            .scaleEffect(configuration.isPressed && !reduced ? 0.94 : 1)
            .brightness(configuration.isPressed ? 0.15 : 0)
            .animation(configuration.isPressed || reduced ? nil : .smooth(duration: 0.16), value: configuration.isPressed)
    }
}

extension View {
    func padSurface(_ shape: RoundedRectangle) -> some View {
        background(shape.fill(Color(white: 0.115)))
            .contentShape(shape)
    }

    func toolbarSurface() -> some View {
        background(Capsule().fill(Color(white: 0.125).gradient))
            .overlay {
                Capsule().strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04), .white.opacity(0.14)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 0.75
                )
                .allowsHitTesting(false)
            }
            .contentShape(Capsule())
    }
}
