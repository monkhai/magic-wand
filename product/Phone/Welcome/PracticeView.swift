import SwiftUI

/// A local input destination. There is no reference to the app's session or Mac here.
struct PracticeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var desk = PracticeDesk()
    @State private var showingKeyboard = false

    var body: some View {
        RemotePanel(input: PanelInput(id: "practice", send: desk.receive),
                    showingKeyboard: $showingKeyboard) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .frame(width: 52, height: 52)
                    .toolbarSurface()
            }
            .accessibilityLabel("End Practice")
            .accessibilityIdentifier("practice.done")
            VStack(spacing: 1) {
                Text("Practice").font(.headline)
                Text("On this device only").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
        } content: {
            PracticeDisplay(desk: desk, typing: showingKeyboard)
                .allowsHitTesting(false)
        }
        .onChange(of: phase) { _, phase in
            if phase == .background {
                showingKeyboard = false
                desk.clearText()
            }
        }
        .onDisappear { desk.clearText() }
    }
}

@Observable
private final class PracticeDesk {
    enum Activity {
        case start, moving, clicking, rightClick, dragging, dropped
        case scrolling, playing, paused, typing, key(String)

        var title: String {
            switch self {
            case .start: "Swipe to move"
            case .moving: "Moving"
            case .clicking: "Click"
            case .rightClick: "Right Click"
            case .dragging: "Dragging"
            case .dropped: "Dropped"
            case .scrolling: "Scrolling"
            case .playing: "Play"
            case .paused: "Pause"
            case .typing: "Typing"
            case let .key(label): label
            }
        }

        var hint: String {
            switch self {
            case .start: "Slide your thumb anywhere on this pad to move the pointer above."
            case .moving: "Tap the left button to click. Hold it for Right Click."
            case .clicking, .rightClick: "Start on the middle button and slide up onto the pad to scroll."
            case .scrolling: "Reverse without lifting to scroll back. Two fingers work on the pad, too."
            case .dragging: "Lift your thumb to drop the wand."
            case .dropped: "Scroll from the middle button or try the keyboard above."
            case .playing, .paused: "On your Mac, the right button plays or pauses media."
            case .typing, .key: "On your Mac, text goes to the selected field."
            }
        }
    }

    var activity = Activity.start
    var cursor = CGPoint(x: 0.68, y: 0.6)
    var wand = CGPoint(x: 0.5, y: 0.5)
    var scroll = CGSize.zero
    var clicks = 0
    var sample = ""
    private var dragging = false
    private var playing = false

    func receive(_ message: ControlMessage) -> Bool {
        switch message {
        case let .move(x, y):
            cursor = CGPoint(x: min(0.96, max(0.04, cursor.x + x / 950)),
                             y: min(0.93, max(0.07, cursor.y + y / 560)))
            if dragging {
                wand = CGPoint(x: min(0.86, max(0.14, cursor.x)), y: min(0.75, max(0.25, cursor.y)))
            }
            activity = dragging ? .dragging : .moving
        case let .scroll(x, y):
            scroll.width += x * 0.4
            scroll.height += y * 0.4
            activity = .scrolling
        case let .click(secondary):
            clicks += 1
            activity = secondary ? .rightClick : .clicking
        case let .drag(down):
            dragging = down
            activity = down ? .dragging : .dropped
        case let .text(text):
            sample = String((sample + text).suffix(36))
            activity = .typing
        case .key(.delete):
            if !sample.isEmpty { sample.removeLast() }
            activity = .typing
        case .key(.playPause):
            playing.toggle()
            activity = playing ? .playing : .paused
        case let .key(key):
            activity = .key(key.rawValue.capitalized)
        default:
            return false
        }
        return true
    }

    func clearText() { sample = "" }
}

private struct PracticeDisplay: View {
    let desk: PracticeDesk
    let typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let tall = proxy.size.height > 250
            let roomy = proxy.size.width >= 600 && tall
            VStack(spacing: roomy ? 36 : tall ? 24 : 8) {
                if proxy.size.height > 120 {
                    board
                        .frame(height: min(roomy ? 390 : 222, proxy.size.height * (tall ? 0.42 : 0.45)))
                        .frame(maxWidth: 720)
                        .accessibilityHidden(true)
                }
                VStack(spacing: 8) {
                    if typing {
                        Text(desk.sample.isEmpty ? "Try typing" : desk.sample)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .privacySensitive()
                            .font(.title3.weight(.medium))
                    }
                    Text(desk.activity.title)
                        .font(typing ? .subheadline : (roomy ? Font.largeTitle : .title2).weight(.semibold))
                        .foregroundStyle(typing ? Color.secondary : Color.primary)
                    if tall && !typing {
                        Text(desk.activity.hint)
                            .font(roomy ? .title3 : .body)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: roomy ? 420 : 290)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var board: some View {
        GeometryReader { proxy in
            let bounds = proxy.size
            let scroll = desk.scroll
            ZStack {
                Canvas { context, size in
                    let step: CGFloat = 22
                    let dx = scroll.width.truncatingRemainder(dividingBy: step)
                    let dy = scroll.height.truncatingRemainder(dividingBy: step)
                    for y in stride(from: dy, to: size.height, by: step) {
                        for x in stride(from: dx, to: size.width, by: step) {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)),
                                         with: .color(.white.opacity(0.2)))
                        }
                    }
                }
                Image(uiImage: UIImage(named: "FoldedWand.png") ?? UIImage())
                    .resizable()
                    .scaledToFit()
                    .frame(height: bounds.height * 0.62)
                    .position(x: bounds.width * desk.wand.x, y: bounds.height * desk.wand.y)
                Image(systemName: "cursorarrow")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2, y: 1)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : desk.clicks)
                    .position(x: bounds.width * desk.cursor.x, y: bounds.height * desk.cursor.y)
            }
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.14)) }
    }
}
