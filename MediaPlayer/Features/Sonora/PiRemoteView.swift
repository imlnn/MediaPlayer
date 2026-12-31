#if os(iOS) || os(macOS)
import Combine
import Foundation
import SonoraKit
import SwiftUI

@MainActor
final class PiRemote: ObservableObject {
    @Published private(set) var state: PlayerState?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    let demo: Bool
    private let client: SonoraClient.PiController
    private var isActive = true
    private let revoked: (SonoraError) -> Void

    init(client: SonoraClient.PiController, demo: Bool, revoked: @escaping (SonoraError) -> Void) {
        self.client = client
        self.demo = demo
        self.revoked = revoked
    }

    func invalidate() {
        isActive = false
        state = nil
        message = nil
    }

    private func readState() async throws {
        let snapshot = try await client.playerState()
        if isActive { state = snapshot }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SonoraError.signInRequired: "Sign in to Sonora again."
        case SonoraError.forbidden: "Your Clavis ID does not have permission for this action."
        case SonoraError.conflict: "The Pi queue changed. Check the latest queue and try again."
        case SonoraError.foreignQueue: "Another player owns this queue."
        case SonoraError.offline: "Raspberry Pi is offline."
        case SonoraError.notFound, SonoraError.invalidRange, SonoraError.streamChanged:
            "This track changed. Refresh the Sonora library."
        case SonoraError.rateLimited: "Too many requests. Try again in a moment."
        case SonoraError.keychain: "Sonora could not access Keychain."
        case SonoraError.browserUnavailable: "Could not open the sign-in window."
        case SonoraError.invalidRequest: "This action is unavailable for the current queue."
        default: "Could not complete the Sonora request. Check your connection and try again."
        }
    }

    func refresh() async {
        guard isActive, !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do { try await readState() }
        catch {
            if !(error is CancellationError) { state = nil; report(error) }
        }
    }

    private func report(_ error: Error) {
        guard isActive else { return }
        if let failure = error as? SonoraError, [.signInRequired, .localSessionExpired, .forbidden].contains(failure) {
            invalidate()
            revoked(failure)
            return
        }
        message = Self.describe(error)
    }

    // Only the explicit confirmation action constructs a replacement command.
    func replace(_ tracks: [SonoraTrack], snapshot: PlayerState) async {
        await send(.play(tracks: tracks.map(\.id), replaceForeign: snapshot.foreign), snapshot: snapshot)
    }

    func send(_ command: PiCommand, snapshot: PlayerState) async {
        guard isActive, !busy else { return }
        guard snapshot.revision == state?.revision else {
            message = Self.describe(SonoraError.conflict)
            return
        }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await client.send(command, using: snapshot)
        } catch {
            report(error)
            if case SonoraError.signInRequired = error { state = nil; return }
        }
        guard isActive else { return }
        // Never replay a command after a timeout or conflict.
        do { try await readState() }
        catch { state = nil; report(error) }
    }
}

struct PiSelection: Identifiable {
    let id = UUID()
    let tracks: [SonoraTrack]
}

struct PiRemoteView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var remote: PiRemote
    @State private var confirmation: PlayerState?
    private let catalog: [String: SonoraTrack]
    private let proposed: [SonoraTrack]

    init(remote: PiRemote, catalog: [SonoraTrack], proposed: [SonoraTrack]) {
        self.remote = remote
        self.catalog = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.proposed = proposed
    }

    var body: some View {
        NavigationStack {
            List {
                if remote.demo {
                    Label("Offline demo · Simulated controls", systemImage: "network.slash")
                }
                if let message = remote.message {
                    Label(message, systemImage: "exclamationmark.triangle")
                }
                if let state = remote.state {
                    if state.state == .offline {
                        Label("Raspberry Pi is offline", systemImage: "hifispeaker.slash")
                    } else {
                        if state.foreign {
                            Label("Another player owns the Pi queue.", systemImage: "lock")
                        } else {
                            controls(state)
                        }
                        if !proposed.isEmpty {
                            Section(proposed.count == 1 ? proposed[0].title : "\(proposed.count) songs") {
                                Button("Play on Pi…", systemImage: "play.fill") { confirmation = state }
                                    .disabled(!canSend(state))
                                if !state.foreign {
                                    Button("Add to Pi Queue", systemImage: "plus") {
                                        send(.add(tracks: proposed.map(\.id)), state)
                                    }.disabled(!canSend(state))
                                }
                                if !canSend(state) { Text("This selection exceeds the Pi queue limit.") }
                            }
                        }
                        queue(state)
                    }
                } else if remote.busy {
                    ProgressView("Reading Pi queue…")
                }
            }
            .disabled(remote.busy)
            .navigationTitle(remote.demo ? "Demo Pi" : "Raspberry Pi")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await remote.refresh() } }
                        .disabled(remote.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Replace the queue on Raspberry Pi?", isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ), titleVisibility: .visible, presenting: confirmation) { snapshot in
                Button("Replace Queue and Play", role: .destructive) {
                    Task { await remote.replace(proposed, snapshot: snapshot) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { snapshot in
                Text(snapshot.foreign ? "This will interrupt another player." :
                     "The Pi will start playing your selection. Playback on this device is independent.")
            }
            .task {
                await remote.refresh()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { break }
                    guard remote.state != nil else { break }
                    if confirmation == nil && remote.message == nil { await remote.refresh() }
                }
            }
        }
        .tint(SonoraStyle.accent(scheme))
#if os(macOS)
        .frame(minWidth: 410, minHeight: 470)
#endif
    }

    private func canSend(_ state: PlayerState) -> Bool {
        (1...300).contains(proposed.count) && proposed.count + state.queue.count <= 2500
    }

    private func send(_ command: PiCommand, _ snapshot: PlayerState) {
        Task { await remote.send(command, snapshot: snapshot) }
    }

    private func controls(_ state: PlayerState) -> some View {
        Section(state.state.rawValue.capitalized) {
            if state.failed { Label("Playback failed on Pi", systemImage: "exclamationmark.triangle") }
            if state.queue.indices.contains(state.position) {
                if let item = catalog[state.queue[state.position]] {
                    VStack(alignment: .leading) {
                        Text(item.title).font(.headline)
                        Text(item.artist).foregroundStyle(.secondary)
                    }
                }
                if state.duration > 0 {
                    PlaybackProgressSlider(playbackTime: state.elapsed, duration: state.duration) { value in
                        send(.seek(seconds: Int(value)), state)
                    }
                }
                HStack(spacing: 24) {
                    Spacer()
                    Button("Previous", systemImage: "backward.fill") { send(.previous, state) }
                    Button(state.state == .play ? "Pause" : "Play",
                           systemImage: state.state == .play ? "pause.fill" : "play.fill") {
                        send(state.state == .play ? .pause : .resume, state)
                    }
                    Button("Next", systemImage: "forward.fill") { send(.next, state) }
                    Button("Stop", systemImage: "stop.fill") { send(.stop, state) }
                    Spacer()
                }
                .buttonStyle(.borderless).labelStyle(.iconOnly).font(.title2)
            }
        }
    }

    private func queue(_ state: PlayerState) -> some View {
        Section("Pi Queue · \(state.queue.count)") {
            if state.queue.isEmpty { Text("Use a song’s menu in Sonora to play it on Pi.") }
            ForEach(state.queue.indices, id: \.self) { index in
                let item = catalog[state.queue[index]]
                HStack {
                    Text("\(index + 1)").foregroundStyle(.secondary)
                    Text(item?.title ?? "Unknown track").lineLimit(1)
                    Spacer()
                    if index == state.position { Image(systemName: "speaker.wave.2.fill") }
                    if !state.foreign {
                        Menu("Queue Actions", systemImage: "ellipsis") {
                            Button("Play Now") { send(.jump(position: index), state) }
                            if index != state.position && state.queue.indices.contains(state.position) {
                                Button("Play Next") { send(.playNext(position: index), state) }
                            }
                            Button("Remove", role: .destructive) { send(.remove(position: index), state) }
                        }.labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                    }
                }
            }
        }
    }
}
#endif
