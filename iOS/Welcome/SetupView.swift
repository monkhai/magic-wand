import SwiftUI

enum MagicWandSite {
    static let home = URL(string: "https://magic-wand.monkhai.dev/")!
    static let support = home.appending(path: "support/")
    static let privacy = home.appending(path: "privacy/")
}

/// Discovery starts only when the person chooses Find a Mac. Neither setup
/// nor local practice needs a network permission or Apple Account check.
struct SetupView: View {
    var isHelp = false
    var connected = false
    let finish: () -> Void

    @State private var next = false
    @State private var practice = false

    var body: some View {
        TourPage(title: "Set up your Mac") {
            DevicesIllustration(withPhone: false)
        } details: {
            VStack(alignment: .leading, spacing: 20) {
                TourNote(symbol: "arrow.down.circle", title: "Get the Mac app",
                         detail: "Open this link on your Mac, or share it with AirDrop.")
                HStack(spacing: 0) {
                    Link("magic-wand.monkhai.dev", destination: MagicWandSite.home)
                        .font(.callout.weight(.medium))
                        .underline()
                        .frame(minHeight: 44, alignment: .leading)
                        .accessibilityLabel("MagicWand for Mac website")
                    Spacer(minLength: 4)
                    ShareLink(item: MagicWandSite.home) {
                        Image(systemName: "square.and.arrow.up")
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .accessibilityLabel("Share Mac download link")
                    .accessibilityIdentifier("setup.share")
                }
                .padding(.leading, 43)
                .padding(.top, -13)

                TourNote(symbol: "menubar.rectangle", title: "Open MagicWand",
                         detail: "Click the menu bar wand. Choose Get Started, then Allow Accessibility.")
                TourNote(symbol: "accessibility", title: "Turn on MagicWand",
                         detail: "In System Settings, go to Privacy & Security → Accessibility. This lets your Mac respond to clicks and typing.")
                if isHelp { HelpLinks() }
            }
        } actions: {
            TourButton("Continue") { next = true }
                .accessibilityIdentifier("setup.continue")
            Button("Try the Controls") { practice = true }
                .font(.body.weight(.medium))
                .frame(minHeight: 44)
                .accessibilityIdentifier("setup.practice")
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $next) {
            ConnectionSetup(connected: connected, finish: finish)
        }
        .fullScreenCover(isPresented: $practice) { PracticeView() }
    }
}

private struct ConnectionSetup: View {
    let connected: Bool
    let finish: () -> Void

    var body: some View {
        TourPage(title: "Connect your devices") {
            DevicesIllustration(withPhone: true)
        } details: {
            VStack(alignment: .leading, spacing: 22) {
                TourNote(symbol: "lock", title: "One Apple Account",
                         detail: "Sign in to iCloud with the same account on both devices. Your input travels directly to your Mac, encrypted.")
                TourNote(symbol: "wifi", title: "Local Network",
                         detail: "Use the same Wi-Fi network. MagicWand needs Local Network access to find your Mac. Choose it to connect.")
                TourNote(symbol: "wave.3.right", title: "Bluetooth is optional",
                         detail: "Bluetooth can help keep the pointer moving when Wi-Fi slows down. No pairing is needed.")
                HelpLinks()
            }
        } actions: {
            TourButton(connected ? "Done" : "Find a Mac", action: finish)
                .accessibilityIdentifier("setup.discover")
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HelpLinks: View {
    var body: some View {
        HStack(spacing: 24) {
            Link("Privacy Policy", destination: MagicWandSite.privacy)
            Link("Support", destination: MagicWandSite.support)
        }
        .font(.subheadline.weight(.medium))
        .underline()
        .frame(maxWidth: .infinity, minHeight: 44)
        .tint(Color(white: 0.78))
    }
}

struct TourPage<Art: View, Details: View, Actions: View>: View {
    let title: String
    @ViewBuilder var art: Art
    @ViewBuilder var details: Details
    @ViewBuilder var actions: Actions

    var body: some View {
        GeometryReader { proxy in
            let roomy = proxy.size.width >= 600
            ScrollView {
                VStack(spacing: 0) {
                    art
                        .frame(height: min(roomy ? 300 : 216, max(116, proxy.size.height * 0.26)))
                        .padding(.bottom, roomy ? 34 : 18)
                        .accessibilityHidden(true)

                    Text(title)
                        .font(.largeTitle.weight(.semibold))
                        .tracking(-0.8)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, roomy ? 36 : 28)

                    details
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if roomy {
                        Color.clear.frame(height: 46)
                    } else {
                        Spacer(minLength: 24)
                    }
                    VStack(spacing: 8) { actions }
                        .frame(maxWidth: 412)
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: roomy ? 560 : 460, minHeight: roomy ? nil : proxy.size.height)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .tint(.white)
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

struct TourButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 22)
                .padding(.vertical, 16)
                .background(.white, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct TourNote: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        let roomy = horizontalSizeClass == .regular
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: symbol)
                .font(.title2.weight(.medium))
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(roomy ? .title3.weight(.semibold) : .headline)
                Text(detail)
                    .font(roomy ? .body : .subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DevicesIllustration: View {
    let withPhone: Bool

    var body: some View {
        GeometryReader { geo in
            let unit = min(geo.size.width / 1.56, geo.size.height)
            ZStack(alignment: .bottom) {
                // Folded paper on the same black field as the launch animation.
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [.gray, .white], startPoint: .top, endPoint: .bottom))
                    .frame(width: unit * 0.19, height: unit * 0.18)
                Capsule()
                    .fill(.white)
                    .frame(width: unit * 0.36, height: 3)
                ZStack {
                    RoundedRectangle(cornerRadius: unit * 0.066)
                        .fill(.black)
                        .strokeBorder(.white.opacity(0.88), lineWidth: 2)
                    Image(uiImage: UIImage(named: "FoldedWand.png") ?? UIImage())
                        .resizable()
                        .scaledToFit()
                        .padding(unit * 0.07)
                }
                .frame(width: unit * 1.36, height: unit * 0.82)
                .padding(.bottom, unit * 0.135)
                if withPhone {
                    ZStack {
                        RoundedRectangle(cornerRadius: unit * 0.065)
                            .fill(.black)
                            .strokeBorder(.white, lineWidth: 2)
                        VStack(spacing: unit * 0.018) {
                            Capsule().fill(.gray).frame(width: unit * 0.1, height: 3)
                            RoundedRectangle(cornerRadius: unit * 0.035)
                                .fill(Color(white: 0.18))
                                .overlay {
                                    Image(systemName: "cursorarrow")
                                        .font(.system(size: unit * 0.1, weight: .medium))
                                }
                            HStack(spacing: unit * 0.014) {
                                ForEach(0..<3) { _ in
                                    RoundedRectangle(cornerRadius: unit * 0.022)
                                        .fill(Color(white: 0.18))
                                }
                            }
                            .frame(height: unit * 0.076)
                        }
                        .padding(unit * 0.037)
                    }
                    .frame(width: unit * 0.31, height: unit * 0.61)
                    .background(.black, in: RoundedRectangle(cornerRadius: unit * 0.06))
                    .padding(4)
                    .background(.black, in: RoundedRectangle(cornerRadius: unit * 0.075))
                    .offset(x: unit * 0.58)
                }
            }
            .offset(x: withPhone ? -unit * 0.035 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
