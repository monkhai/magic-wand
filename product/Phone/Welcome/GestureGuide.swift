import SwiftUI

struct GestureGuide: View {
    @Environment(\.dismiss) private var dismiss
    @State private var practice = false

    var body: some View {
        NavigationStack {
            TourPage(title: "One-handed control") {
                ScrollIllustration()
            } details: {
                VStack(alignment: .leading, spacing: 18) {
                    TourNote(symbol: "arrow.up.and.down", title: "Scroll with your thumb",
                             detail: "Start on the middle button. Slide onto the pad and back without lifting. Faster swipes scroll farther.")
                    TourNote(symbol: "cursorarrow.click", title: "Move and click",
                             detail: "Swipe the pad to move. Tap the left button to click, tap twice to double-click, or hold it for Right Click.")
                    TourNote(symbol: "hand.draw", title: "Drag",
                             detail: "Hold still on the pad for a moment, then move. Lift to drop. Two fingers on the pad scroll instead.")
                    TourNote(symbol: "keyboard", title: "Type on your Mac",
                             detail: "Click a text field on your Mac, then tap the keyboard. Type directly into the field.")
                    TourNote(symbol: "playpause.fill", title: "Play or pause",
                             detail: "Tap the right button to control media on your Mac.")
                }
            } actions: {
                TourButton("Try the Controls") { practice = true }
                    .accessibilityIdentifier("guide.practice")
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("guide.done")
                }
            }
        }
        .tint(.white)
        .fullScreenCover(isPresented: $practice) { PracticeView() }
    }
}

private struct ScrollIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let radius = height * 0.074
            let control = height * 0.225
            let distance = height * 0.54
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: radius)
                    .fill(Color(white: 0.11))
                    .overlay(alignment: .bottom) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: height * 0.14, weight: .light))
                            .foregroundStyle(.secondary)
                            .offset(y: -distance * 0.64)
                    }
                HStack(spacing: 4) {
                    ForEach(["cursorarrow.click", "arrow.up.and.down", "playpause.fill"], id: \.self) { symbol in
                        Image(systemName: symbol)
                            .font(.system(size: height * 0.095, weight: .medium))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(symbol == "arrow.up.and.down" ? Color(white: 0.32) : Color(white: 0.11),
                                        in: RoundedRectangle(cornerRadius: radius))
                    }
                }
                .frame(height: control)
            }
            .frame(width: height * 0.89)
            .overlay(alignment: .bottom) {
                Circle()
                    .fill(.white.opacity(0.34))
                    .strokeBorder(.white.opacity(0.92), lineWidth: 1.5)
                    .frame(width: control * 0.9, height: control * 0.9)
                    .padding(.bottom, control * 0.05)
                    .keyframeAnimator(initialValue: 0.0, repeating: !reduceMotion) { mark, progress in
                        mark.offset(y: -distance * progress)
                    } keyframes: { _ in
                        LinearKeyframe(0, duration: 0.45)
                        CubicKeyframe(1, duration: 0.88)
                        CubicKeyframe(0, duration: 0.88)
                    }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
