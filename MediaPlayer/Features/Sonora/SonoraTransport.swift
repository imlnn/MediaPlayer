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
            Button(model.showsPause ? "Pause" : "Play",
                   systemImage: model.showsPause ? "pause.fill" : "play.fill",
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
            GeometryReader { proxy in
                ScrollView {
                    details(in: proxy.size)
                        .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.center, for: .alignment)
            }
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
    private func details(in size: CGSize) -> some View {
        let wide = size.width >= 580 && size.width > size.height && !typeSize.isAccessibilitySize
        let layout = wide ? AnyLayout(HStackLayout(spacing: 30)) : AnyLayout(VStackLayout(spacing: 22))
        let width = min(size.width, wide ? 890 : 450)
        let artLimit = wide ? width * 0.39 : min(width - 44, typeSize.isAccessibilitySize ? 180 : 340)
        let edge = max(100, min(artLimit, size.height - (wide ? 94 : 382)))
        return VStack(spacing: wide ? 8 : 16) {
            HStack {
                Button { showDetails = false } label: {
                    Image(systemName: "chevron.down").frame(width: 50, height: 50).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close player")
                Spacer()
                Text("Now Playing").font(.headline)
                Spacer()
                AudioRoutePickerButton(usesGlassBackground: true)
            }
            if let track = model.current {
                layout {
                    SonoraArtwork(model: model, track: track, size: edge)
                        .background(SonoraStyle.ink)
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.08)) }
                        .shadow(color: .black.opacity(0.16), radius: 14, y: 7)
                    VStack(spacing: wide ? 12 : 18) {
                        songDetails(track)
                        progress
                        controls
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, wide ? 8 : 16)
        .padding(.bottom, wide ? 14 : 26)
        .frame(maxWidth: width)
    }

    private func songDetails(_ track: SonoraTrack) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(track.artist).font(.title3).foregroundStyle(.secondary)
                    Text(track.album).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                SonoraTrackActions(model: model, track: track)
            }
            Text(model.isBuffering ? "Buffering…" : (model.isDemo ? "Demo" : model.saved[track.id] == nil ? "S3" : "Downloaded") +
                 " · " + track.sonoraFormat)
                .font(.caption.bold()).foregroundStyle(SonoraStyle.accent(scheme))
        }
    }
#endif

    private var metadata: some View {
        HStack(spacing: 12) {
            if let track = model.current { SonoraArtwork(model: model, track: track, size: 48) }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.current?.title ?? "Sonora").font(.headline)
                Text(model.isBuffering ? "Buffering…" : model.current?.artist ?? (model.connected ? "Choose a song" : "Sign in with Clavis ID"))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isPreparing || model.isBuffering { ProgressView().controlSize(.small) }
#if os(macOS)
            if let track = model.current, !inMenuBar {
                SonoraTrackActions(model: model, track: track)
            }
#endif
        }
    }

    private var progress: some View {
        let control = model.seekControl
        return SonoraProgress(time: model.playbackTime, duration: model.duration, control: control)
            .id(control.id)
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
            let active = model.showsPause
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

private struct SonoraTrackActions: View {
    @ObservedObject var model: SonoraPlayer
    let track: SonoraTrack
    @State private var showQueue = false
    @State private var details: SonoraTrack?
    @State private var proposal: PiSelection?

    var body: some View {
        Menu {
            Button("Playing Next", systemImage: "list.bullet") { showQueue = true }
            Button("Track Info", systemImage: "info.circle") { details = track }
            if let remote = model.pi {
                Button(remote.demo ? "Play on Demo Pi…" : "Play on Raspberry Pi…", systemImage: "hifispeaker") {
                    guard model.pi === remote else { return }
                    proposal = PiSelection(tracks: [track])
                }
            }
        } label: {
            Image(systemName: "ellipsis")
#if os(iOS)
                .font(.headline)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 44, height: 44)
                .background(.quaternary, in: Circle())
                .contentShape(Circle())
#endif
        }
        .accessibilityLabel("Track actions")
        .menuIndicator(.hidden)
#if os(macOS)
        .menuStyle(.borderlessButton)
        .fixedSize()
#else
        .buttonStyle(.plain)
#endif
        .sheet(isPresented: $showQueue) { SonoraQueueView(model: model) }
        .onChange(of: model.isSelected) { if !model.isSelected { showQueue = false } }
        .sheet(item: $details) { SonoraTrackInfo(item: $0, model: model) }
        .sheet(item: $proposal) { selection in
            if let remote = model.pi {
                PiRemoteView(remote: remote, catalog: model.catalog, proposed: selection.tracks)
            }
        }
        .onChange(of: model.pi.map(ObjectIdentifier.init)) { proposal = nil }
    }
}

private struct SonoraProgress: View {
    @ObservedObject var time: PlaybackTimeState
    let duration: TimeInterval?
    let control: SonoraPlayer.SeekControl

    var body: some View {
        PlaybackProgressSlider(
            playbackTime: time.value, duration: duration,
            onSeekStart: { control.begin() }, onSeek: control.commit
        )
#if os(macOS)
            .controlSize(.small)
#endif
    }
}
#endif
