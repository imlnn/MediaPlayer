#if os(iOS) || os(macOS)
import SwiftUI
import SonoraKit

struct SonoraQueueView: View {
    @ObservedObject var model: SonoraPlayer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            List {
                if model.isSelected, let queue = model.queue {
                    nowPlaying(queue)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    Section("Up Next") {
                        if queue.upcoming.isEmpty {
                            Text(endMessage).foregroundStyle(.secondary)
                                .listRowSeparator(.hidden)
                        } else {
                            upcoming(queue.upcoming, revision: model.queueRevision)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background { if scheme == .dark { SonoraStyle.surface.ignoresSafeArea() } }
            .navigationTitle("Playing Next")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
#if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    EditButton().disabled(model.queue?.upcoming.isEmpty != false)
                }
#endif
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(SonoraStyle.accent(scheme))
#if os(macOS)
        .frame(minWidth: 400, minHeight: 420)
#else
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationBackground(scheme == .dark ? SonoraStyle.surface : Color(uiColor: .systemBackground))
        .presentationDragIndicator(.visible)
#endif
    }

    private var endMessage: String {
        switch model.mode.repeatMode {
        case .off: "The queue ends after the current track."
        case .queue: "The queue will start again."
        case .one: "The current track will repeat."
        }
    }

    private func nowPlaying(_ queue: PlaybackQueue<SonoraTrack>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Now Playing", systemImage: "waveform")
                Spacer()
                Text("\(queue.index + 1) of \(queue.entries.count)").monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SonoraStyle.accent(scheme))
            song(queue.current.track, current: true)
        }
        .padding(14)
        .background(SonoraStyle.accent(scheme).opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .contain)
    }

    private func song(_ track: SonoraTrack, current: Bool = false) -> some View {
        HStack(spacing: 12) {
            SonoraArtwork(model: model, track: track, size: current ? 64 : 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).font(current ? .headline : .body.weight(.medium))
                Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize, track.seconds > 0 {
                Text(TrackDurationFormatter.string(from: Double(track.seconds)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func upcoming(_ entries: ArraySlice<PlaybackQueue<SonoraTrack>.Entry>, revision: UUID) -> some View {
        ForEach(entries.enumerated(), id: \.element.id) { offset, entry in
            let position = entries.startIndex + offset + 1
            Button {
                Task { await model.playUpcoming(id: entry.id, revision: revision) }
            } label: {
                HStack(spacing: 12) {
                    Text("\(position)").monospacedDigit().foregroundStyle(.secondary)
                    song(entry.track)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(position). \(entry.track.title), \(entry.track.artist)")
            .contextMenu {
                Button("Remove from Queue", systemImage: "trash", role: .destructive) {
                    model.removeUpcoming(ids: [entry.id], revision: revision)
                }
            }
        }
        .onMove { offsets, destination in
            model.moveUpcoming(from: offsets, to: destination, revision: revision)
        }
        .onDelete { offsets in
            let ids = offsets.map { entries[entries.startIndex + $0].id }
            model.removeUpcoming(ids: Set(ids), revision: revision)
        }
    }
}
#endif
