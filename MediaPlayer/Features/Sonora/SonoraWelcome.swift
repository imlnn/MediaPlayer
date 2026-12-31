#if os(iOS) || os(macOS)
import SwiftUI
import MusicKit

enum SonoraStyle {
    static let gold = Color(red: 1, green: 181 / 255, blue: 96 / 255)
    static let ink = Color(red: 19 / 255, green: 20 / 255, blue: 22 / 255)
    static let surface = Color(red: 27 / 255, green: 28 / 255, blue: 32 / 255)

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? gold : Color(red: 0.57, green: 0.27, blue: 0.04)
    }
}

struct SonoraActionStyle: ButtonStyle {
    var primary = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(primary ? SonoraStyle.ink : Color.primary)
            .background(primary ? SonoraStyle.gold : Color.secondary.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 15))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct SonoraWelcome: View {
    @ObservedObject var library: MusicLibraryViewModel
    @ObservedObject var sonora: SonoraPlayer
    let signIn: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "waveform")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(SonoraStyle.gold)
                    .frame(width: 88, height: 88)
                    .background(SonoraStyle.surface, in: RoundedRectangle(cornerRadius: 24))
                    .accessibilityHidden(true)
                Text("Sonora").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Sign in with Clavis ID to stream your FLAC library and save albums for offline listening.")
                    .foregroundStyle(.secondary)
                VStack(spacing: 10) {
                    Button("Sign in to Sonora", action: signIn)
                        .buttonStyle(SonoraActionStyle())
                    Button("Try Offline Demo") { Task { await sonora.tryDemo() } }
                        .buttonStyle(SonoraActionStyle(primary: false))
                }
                .padding(.top, 8)
                .disabled(sonora.isLoading)
                if sonora.isLoading { ProgressView().accessibilityLabel("Loading Sonora") }
                Divider().padding(.vertical, 4)
                Text("Your device’s Music library is optional.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if library.authorizationStatus == .notDetermined {
                    Button { Task { await library.requestAuthorization() } } label: {
                        Label("Connect Music Library", systemImage: "music.note")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(SonoraStyle.accent(scheme))
                } else if library.authorizationStatus == .denied {
                    Button("Music Access in Settings", action: AppSettingsOpener.open)
                        .frame(minHeight: 44)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 360)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background { if scheme == .dark { SonoraStyle.ink.ignoresSafeArea() } }
    }
}
#endif
