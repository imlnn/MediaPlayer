#if os(iOS) || os(macOS)
import SwiftUI
import SonoraKit

struct SonoraTrackInfo: View {
    let item: SonoraTrack
    @ObservedObject var model: SonoraPlayer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 16) {
                    SonoraArtwork(model: model, track: item, size: 96)
                    VStack(alignment: .leading) {
                        Text(item.title).font(.headline)
                        Text(item.artist)
                        Text(item.album).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Source", value: model.isDemo ? "Sonora Demo" : "Sonora · S3")
                LabeledContent("Audio", value: item.sonoraFormat)
                if item.number > 0 { LabeledContent("Track", value: String(item.number)) }
                if let disc = item.disc, disc > 0 { LabeledContent("Disc", value: String(disc)) }
                if let label = item.label { LabeledContent("Label", value: label) }
                if let year = item.year { LabeledContent("Year", value: String(year)) }
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                LabeledContent("Folder", value: item.folder)
            }
            .navigationTitle("Track Info")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .tint(SonoraStyle.accent(scheme))
#if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
#endif
    }
}
#endif
