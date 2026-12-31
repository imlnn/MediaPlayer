#if os(macOS) || os(iOS)
#if os(macOS)
import AppKit
#endif
import SonoraKit
import SwiftUI

struct SonoraTransport: View {
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
#else
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showDetails = false
#endif
    @ObservedObject var model: SonoraPlayer
    var compact = false
    var inMenuBar = false

    var body: some View {
#if os(iOS)
        HStack(spacing: 8) {
            Button { showDetails = true } label: { metadata.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("Open player")
                .accessibilityValue([model.current?.title, model.current?.artist].compactMap { $0 }.joined(separator: ", "))
            Button(model.isPlaying || model.isPreparing ? "Pause" : "Play",
                   systemImage: model.isPlaying || model.isPreparing ? "pause.fill" : "play.fill",
                   action: model.toggle)
                .frame(width: 44, height: 44)
            Button("Next", systemImage: "forward.fill") { Task { await model.step(1) } }
                .frame(width: 44, height: 44)
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .buttonStyle(SonoraTransportButton())
        .tint(SonoraStyle.accent(scheme))
        .sheet(isPresented: $showDetails) {
            ScrollView {
                details
                    .frame(maxWidth: 450)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            .background { if scheme == .dark { SonoraStyle.surface.ignoresSafeArea() } }
            .tint(SonoraStyle.accent(scheme))
            .presentationDragIndicator(.visible)
        }
#else
        if compact {
            VStack(spacing: 12) {
                HStack {
                    metadata
                    Button("Show Library", systemImage: "music.note.list") {
                        openWindow(id: MainWindowNavigation.windowID)
                        NSApp.activate()
                    }
                    .labelStyle(.iconOnly)
                    if inMenuBar {
                        Button("Quit Trackfold", systemImage: "power") { NSApp.terminate(nil) }
                            .labelStyle(.iconOnly)
                    }
                }
                if model.current != nil {
                    progress
                    controls
                }
            }
        } else {
            HStack(spacing: 20) {
                metadata.frame(minWidth: 140, idealWidth: 210, maxWidth: 270)
                controls
                progress.frame(minWidth: 115)
            }
        }
#endif
    }

#if os(iOS)
    private var details: some View {
        VStack(spacing: 20) {
            HStack {
                Button { showDetails = false } label: {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close player")
                Spacer()
                Text("Now Playing").font(.headline)
                Spacer()
                AudioRoutePickerButton(usesGlassBackground: true)
            }
            if let track = model.current {
                GeometryReader { proxy in
                    SonoraArtwork(model: model, track: track, size: proxy.size.width)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: typeSize.isAccessibilitySize ? 180 : 340)
                VStack(spacing: 6) {
                    Text(track.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(track.artist).font(.title3).foregroundStyle(.secondary)
                    Text(track.album).font(.subheadline).foregroundStyle(.secondary)
                    Text((model.isDemo ? "Demo" : model.saved[track.id] == nil ? "S3" : "Downloaded") +
                         " · " + track.sonoraFormat)
                        .font(.caption.bold()).foregroundStyle(SonoraStyle.accent(scheme))
                }.multilineTextAlignment(.center)
            }
            progress
            controls
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 30)
    }
#endif

    private var metadata: some View {
        HStack(spacing: 12) {
            if let track = model.current { SonoraArtwork(model: model, track: track, size: 48) }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.current?.title ?? "Sonora").font(.headline)
                Text(model.current?.artist ?? (model.connected ? "Choose a song" : "Sign in with Clavis ID"))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isPreparing { ProgressView().controlSize(.small) }
        }
    }

    private var progress: some View {
        SonoraProgress(time: model.playbackTime, duration: model.duration, onSeek: model.seek)
            .id(model.current?.id)
            .disabled(model.isPreparing)
    }

    private var controls: some View {
        HStack(spacing: controlSpacing) {
            Button("Shuffle", systemImage: "shuffle") {
                var mode = model.mode
                mode.shuffle.toggle()
                model.setMode(mode)
            }
            .foregroundStyle(model.mode.shuffle ? Color.accentColor : .secondary)
            Button("Previous", systemImage: "backward.fill") { Task { await model.step(-1) } }
            let active = model.isPlaying || model.isPreparing
#if os(iOS)
            Button(action: model.toggle) {
                Image(systemName: active ? "pause.fill" : "play.fill")
                    .font(.title).foregroundStyle(SonoraStyle.ink)
                    .frame(width: 64, height: 64)
                    .background(SonoraStyle.gold, in: Circle())
            }
            .accessibilityLabel(active ? "Pause" : "Play")
#else
            Button(active ? "Pause" : "Play", systemImage: active ? "pause.fill" : "play.fill", action: model.toggle)
                .font(.title2)
                .frame(width: 36, height: 36)
                .background(.quaternary, in: Circle())
#endif
            Button("Next", systemImage: "forward.fill") { Task { await model.step(1) } }
            Menu("Repeat", systemImage: model.mode.repeatMode == .one ? "repeat.1" : "repeat") {
                Picker("Repeat", selection: Binding(
                    get: { model.mode.repeatMode },
                    set: { model.setMode(PlaybackMode(shuffle: model.mode.shuffle, repeatMode: $0)) }
                )) {
                    ForEach(PlaybackMode.Repeat.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.inline)
            }
            .foregroundStyle(model.mode.repeatMode == .off ? Color.secondary : .accentColor)
#if os(macOS)
            .menuStyle(.borderlessButton)
#endif
            .menuIndicator(.hidden)
            .fixedSize()
#if os(macOS)
            AudioRoutePickerButton()
#endif
        }
        .font(.title3)
        .labelStyle(.iconOnly)
#if os(iOS)
        .buttonStyle(SonoraTransportButton())
#else
        .buttonStyle(.plain)
#endif
    }

    private var controlSpacing: CGFloat {
#if os(iOS)
        8
#else
        15
#endif
    }
}

#if os(iOS)
private struct SonoraTransportButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
#endif

private struct SonoraProgress: View {
    @ObservedObject var time: PlaybackTimeState
    let duration: TimeInterval?
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        PlaybackProgressSlider(playbackTime: time.value, duration: duration, onSeek: onSeek)
#if os(macOS)
            .controlSize(.small)
#endif
    }
}
#endif
