import AVFoundation
import SwiftUI

struct WelcomeView: View {
    private enum Stage {
        case folding, lifting, title, ready
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 42
    @State private var player: AVPlayer?
    @State private var stage: Stage = .folding
    private var showsTitle: Bool { stage == .title || stage == .ready }
    private let movie = Bundle.main.url(forResource: "FoldingWand", withExtension: "mp4")
    var replay = false
    let finish: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let compact = verticalSizeClass == .compact
            let height = proxy.size.height
            let roomy = !compact && proxy.size.width >= 600
            let inset = roomy ? max(0, (height - 1030) / 2) : 0
            let side = min(roomy ? 500 : 440, proxy.size.width, height * (compact ? 0.44 : 0.47))
            // Center on the display, including the unequal space above and below the safe area.
            let center = (height + proxy.safeAreaInsets.bottom - proxy.safeAreaInsets.top) / 2
            let top = compact ? 0 : inset + min(52, height * 0.25 - side / 2)
            let bottom = compact ? 8 : inset + 20
            ScrollView {
                VStack(spacing: 0) {
                    artwork
                        .frame(width: side, height: side)
                        .offset(y: stage == .folding ? center - top - side / 2 : 0)
                        .padding(.top, top)
                        .zIndex(1)
                    details(compact: compact)
                        .frame(maxWidth: compact ? 540 : roomy ? 412 : 370,
                               minHeight: height - top - side - bottom)
                        .padding(.horizontal, 24)
                        .padding(.bottom, bottom)
                        .allowsHitTesting(stage == .ready)
                        .accessibilityHidden(stage != .ready)
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDisabled(stage != .ready)
        }
        .background(Color.black.ignoresSafeArea())
        .multilineTextAlignment(.center)
        .preferredColorScheme(.dark)
        .statusBarHidden(stage != .ready)
        .onAppear {
            if reduceMotion { stage = .ready }
            else if player == nil && stage == .folding { play() }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { player?.pause() }
            else if stage == .folding { player?.play() }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { skip() }
        }
        .task(id: stage) { await advanceReveal() }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            guard stage == .folding else { return }
            // The paused player holds the final frame throughout the lift.
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.52)) {
                stage = reduceMotion ? .ready : .lifting
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { note in
            guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
            skip()
        }
        .onDisappear { player?.pause() }
    }

    private var artwork: some View {
        ZStack {
            if let poster = UIImage(named: "FoldedWand.png") {
                Image(uiImage: poster)
                    .resizable()
                    .scaledToFit()
                    .opacity(stage == .folding ? 0 : 1)
                    .accessibilityHidden(true)
            }
            if let player, let item = player.currentItem {
                FoldingWand(player: player)
                    .allowsHitTesting(false)
                    .onReceive(item.publisher(for: \.status)) { status in
                        if status == .failed { skip() }
                    }
            }
            Button { stage == .ready ? play() : skip() } label: {
                Color.clear
                    .overlay(alignment: .bottomTrailing) {
                        if stage == .ready && movie != nil {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 44, height: 44)
                                .background(.white.opacity(0.1), in: Circle())
                                .padding(10)
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(stage == .ready ? "Replay folding animation" : "Skip animation")
            .accessibilityIdentifier(stage == .ready ? "welcome.replay" : "welcome.skip")
            .disabled(movie == nil)
        }
    }

    private func details(compact: Bool) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                Text("MagicWand")
                    .font(.system(size: min(titleSize, compact ? 30 : 62), weight: .semibold))
                    .tracking(-1.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityAddTraits(.isHeader)
                Text("A trackpad and keyboard for your Mac.")
                    .font(compact ? .body : .title3)
                    .foregroundStyle(.secondary)
                    .padding(.top, compact ? 3 : 8)
                    .frame(maxWidth: compact ? 470 : 280)
            }
            .scaleEffect(showsTitle ? 1 : 0.7)
            .opacity(showsTitle ? 1 : 0)

            Spacer(minLength: compact ? 10 : 32)

            VStack(spacing: 0) {
                Text("You’ll need MagicWand on your Mac and the same Apple Account on both devices.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: compact ? 480 : 310)
                    .padding(.bottom, compact ? 10 : 18)
                Button(action: finish) {
                    Text(replay ? "Done" : "Get Started")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 12 : 17)
                        .background(.white, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("welcome.continue")
            }
            .opacity(stage == .ready ? 1 : 0)
        }
    }

    private func play() {
        guard let movie else { stage = .ready; return }
        let next = AVPlayer(url: movie)
        next.isMuted = true
        next.actionAtItemEnd = .pause
        player = next
        stage = .folding
        if phase == .active { next.play() }
    }

    private func skip() {
        player?.pause()
        player = nil
        stage = .ready
    }

    // Start each beat while the previous one is settling. Changing stage cancels
    // the pending step if the user skips or turns on Reduce Motion.
    private func advanceReveal() async {
        guard stage == .lifting || stage == .title else { return }
        do {
            try await Task.sleep(for: .milliseconds(280))
        } catch {
            return
        }
        switch stage {
        case .lifting:
            withAnimation(.timingCurve(0.27, 0.52, 0.36, 1, duration: 0.5)) {
                stage = .title
            }
        case .title:
            withAnimation(.easeOut(duration: 0.34)) { stage = .ready }
        case .folding, .ready:
            break
        }
    }
}

private struct FoldingWand: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.isUserInteractionEnabled = false
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        if surface.playerLayer.player !== player { surface.playerLayer.player = player }
    }

    static func dismantleUIView(_ surface: Surface, coordinator: ()) {
        surface.playerLayer.player = nil
    }
}
