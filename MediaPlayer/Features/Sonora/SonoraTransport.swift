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
                .accessibilityHint("Show playback controls")
            Button(model.isPlaying || model.isPreparing ? "Pause" : "Play",
                   systemImage: model.isPlaying || model.isPreparing ? "pause.fill" : "play.fill",
                   action: model.toggle)
                .frame(width: 44, height: 44)
            Button("Next", systemImage: "forward.fill") { Task { await model.step(1) } }
                .frame(width: 44, height: 44)
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .sheet(isPresented: $showDetails) {
            ViewThatFits(in: .vertical) {
                details
                ScrollView { details }
            }
            .presentationDetents([.medium, .large])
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
            if let track = model.current {
                SonoraArtwork(model: model, track: track, size: 132)
                VStack(spacing: 4) {
                    Text(track.title).font(.headline)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                    Text(model.saved[track.id] == nil ? "S3 · FLAC" : "S3 · Downloaded")
                        .font(.caption).foregroundStyle(.secondary)
                }.multilineTextAlignment(.center)
            }
            progress
            controls
        }
        .padding(24)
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
        HStack(spacing: 15) {
            Button("Shuffle", systemImage: "shuffle") {
                var mode = model.mode
                mode.shuffle.toggle()
                model.setMode(mode)
            }
            .foregroundStyle(model.mode.shuffle ? Color.accentColor : .secondary)
            Button("Previous", systemImage: "backward.fill") { Task { await model.step(-1) } }
            let active = model.isPlaying || model.isPreparing
            Button(active ? "Pause" : "Play", systemImage: active ? "pause.fill" : "play.fill", action: model.toggle)
                .font(.title2)
                .frame(width: 36, height: 36)
                .background(.quaternary, in: Circle())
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
            AudioRoutePickerButton()
        }
        .font(.title3)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
    }
}

private struct SonoraProgress: View {
    @ObservedObject var time: PlaybackTimeState
    let duration: TimeInterval?
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        PlaybackProgressSlider(playbackTime: time.value, duration: duration, onSeek: onSeek)
            .controlSize(.small)
    }
}
#endif
