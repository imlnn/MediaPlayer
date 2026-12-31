//
//  ContentView.swift
//  MediaPlayer
//
//  Created by Andrey Pantyuhin on 31.05.2026.
//

import MusicKit
import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var tagEditor: TagEditorModel
#endif

    let player: MusicPlayerViewModel
    @ObservedObject var library: MusicLibraryViewModel
#if os(macOS)
    @ObservedObject var mainWindowNavigation: MainWindowNavigation
    @State private var checkedSonoraSession = false
#endif
#if os(iOS) || os(macOS)
    @ObservedObject var sonora: SonoraPlayer
    @State private var confirmSignOut = false
    @State private var showPi = false
    @State private var windowReader = SonoraWindowReader.Anchor()
    @State private var confirmReplacement = false
    @State private var missingWindow = false
#endif
    @State private var navigationPath: [LibraryNavigationDestination] = []
    @State private var history = LibraryHistory()
    @State private var isShowingQuickSearch = false
    @State private var bottomAccessoryHeight: CGFloat = 0
    @State private var isShowingNowPlaying = false
    @AppStorage(PlayerSettingsKey.smartArtistSeparatorCharacters)
    private var smartArtistSeparatorCharacters =
        SmartArtistGroupingSettings.defaultSeparatorCharacters
    @AppStorage(PlayerSettingsKey.usesSmartArtistGrouping)
    private var usesSmartArtistGrouping = false
    @AppStorage(PlayerSettingsKey.resumesPlaybackOnLaunch)
    private var resumesPlaybackOnLaunch = false
#if os(iOS)
    @State private var isShowingSettings = false
    @State private var pendingNowPlayingDestination: LibraryNavigationDestination?
#endif

    var body: some View {
#if os(iOS)
        GeometryReader { geometry in
            let bottomInset = geometry.safeAreaInsets.bottom
            // A keyboard inset is much larger than the device's bottom edge inset.
            let deviceBottomInset =
                bottomInset < geometry.size.height / 4 ? bottomInset : 0

            content(bottomSafeAreaInset: deviceBottomInset)
                .frame(
                    width: geometry.size.width,
                    height: geometry.size.height + deviceBottomInset,
                    alignment: .top
                )
        }
#else
        content(bottomSafeAreaInset: 0)
#endif
    }

    private func content(bottomSafeAreaInset: CGFloat) -> some View {
        Group {
#if os(iOS)
            ZStack(alignment: .bottom) {
                navigationContent
                if sonora.isSelected && sonora.current != nil {
                    SonoraTransport(model: sonora, compact: true)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .padding(.bottom, bottomSafeAreaInset)
                        .background(.bar)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomAccessoryHeight = $0 }
                } else {
                    bottomAccessory(bottomSafeAreaInset: bottomSafeAreaInset)
                }
            }
            .background { SonoraWindowReader(anchor: windowReader) }
#elseif os(macOS)
            navigationContent
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if sonora.isSelected, sonora.current != nil {
                        SonoraTransport(model: sonora)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(.bar)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !sonora.isSelected {
                        bottomAccessory(bottomSafeAreaInset: bottomSafeAreaInset)
                    }
                }
#else
            navigationContent
#endif
        }
#if os(iOS) || os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let message = sonora.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.circle")
                    Text(message)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark", action: sonora.dismissError)
                        .labelStyle(.iconOnly)
                }
                .padding(10)
                .background(.bar)
            }
        }
        .task {
            await sonora.refresh()
#if os(macOS)
            checkedSonoraSession = true
            openRequestedMainWindowDestination()
#endif
        }
        .onChange(of: sonora.pi == nil) { if sonora.pi == nil { showPi = false } }
        .sheet(isPresented: $showPi) {
            if let remote = sonora.pi {
                PiRemoteView(remote: remote, catalog: sonora.catalog, proposed: [])
            }
        }
        .alert("Can’t open Clavis ID", isPresented: $missingWindow) {
            Button("OK", role: .cancel) {}
        } message: { Text("Return to the library and try again.") }
        .confirmationDialog("Replace downloads on this device?", isPresented: $confirmReplacement, titleVisibility: .visible) {
            Button("Sign In and Replace Downloads", role: .destructive, action: signIn)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Signing in again removes offline copies from the previous session. Cancelling keeps them.")
        }
        .onChange(of: sonora.hasLibrary) {
            if sonora.hasLibrary {
                navigationPath = []
                library.section = sonora.isDemo ? .albums : .songs
                if sonora.isDemo { library.searchText = "" }
            }
        }
        .confirmationDialog("Sign out of Sonora?", isPresented: $confirmSignOut) {
            Button("Sign Out and Remove Downloads", role: .destructive) {
                Task { await sonora.disconnect() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes downloaded FLACs from this device. Your S3 library stays unchanged.")
        }
#endif
#if os(iOS)
        .sheet(
            isPresented: $isShowingNowPlaying,
            onDismiss: openPendingNowPlayingDestination
        ) {
            NowPlayingFullScreenView(
                player: player,
                onOpenArtist: openArtistFromNowPlaying,
                onOpenAlbum: openAlbumFromNowPlaying
            )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingQuickSearch) {
            if sonora.hasLibrary {
                SharedQuickSearch(library: library, player: player, sonora: sonora)
            } else {
                QuickSearchView(library: library, player: player)
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            PlayerSettingsView()
        }
#endif
        .task {
            updateSmartArtistGrouping()
            await loadLibraryAndRestorePlayback()
#if os(macOS)
            openRequestedMainWindowDestination()
#endif
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                player.refreshPlaybackState()

                Task {
                    await loadLibraryAndRestorePlayback()
                }
            } else {
                player.savePlaybackPosition()
            }
        }
        .onChange(of: usesSmartArtistGrouping) {
            resetNavigation()
            updateSmartArtistGrouping()
        }
        .onChange(of: smartArtistSeparatorCharacters) {
            resetNavigation()
            updateSmartArtistGrouping()
        }
        .onReceive(library.$songs) { songs in
            player.refreshMetadata(from: songs)
        }
#if os(macOS)
        .background {
            SonoraWindowReader(anchor: windowReader, attached: openRequestedMainWindowDestination)
        }
        .onChange(of: mainWindowNavigation.request) {
            openRequestedMainWindowDestination()
        }
        .onChange(of: sonora.isLoading) {
            if !sonora.isLoading { openRequestedMainWindowDestination() }
        }
#endif
        .alert(
            "Error",
            isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        library.clearError()
                    }
                }
            )
        ) {
            Button("OK", action: library.clearError)
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private var needsSource: Bool {
#if os(iOS) || os(macOS)
        !sonora.hasLibrary && library.authorizationStatus != .authorized
#else
        false
#endif
    }

    @ViewBuilder private var libraryRoot: some View {
#if os(iOS) || os(macOS)
        if needsSource {
            SonoraWelcome(library: library, sonora: sonora, signIn: onOpenSonora)
        } else if sonora.hasLibrary && [.songs, .artists, .albums].contains(library.section) {
            SharedLibraryView(library: library, player: player, sonora: sonora)
        } else {
            MusicLibraryView(library: library, player: player)
        }
#else
        MusicLibraryView(library: library, player: player)
#endif
    }

    @ViewBuilder private var navigationContent: some View {
#if os(iOS)
        if needsSource {
            libraryStack
        } else {
            libraryStack.searchable(text: $library.searchText,
                placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search library")
        }
#else
        libraryStack
#endif
    }

    private var libraryStack: some View {
        NavigationStack(path: Binding(
            get: { navigationPath },
            set: { newPath in
                var next = currentPage
                next.path = newPath
                navigate(to: next, nativePop: newPath.count < navigationPath.count)
            }
        )) {
            libraryRoot
            .navigationTitle(needsSource ? "" : library.section.title)
            .toolbar {
                if navigationPath.isEmpty && (history.canGoBack || history.canGoForward) {
                    ToolbarItemGroup(placement: .navigation) {
                        Button("Back", systemImage: "chevron.backward", action: goBack)
                            .disabled(!history.canGoBack)
                        Button("Forward", systemImage: "chevron.forward", action: goForward)
                            .disabled(!history.canGoForward)
                    }
                }
#if os(macOS)
                ToolbarItemGroup(placement: .primaryAction) {
                    if library.authorizationStatus == .authorized || sonora.hasLibrary,
                       navigationPath.isEmpty {
                        MacLibrarySearchField(text: $library.searchText)
                            .frame(width: 230)
                    }

                    if library.authorizationStatus == .authorized {
                        libraryMenu
                    }

                    sonoraAccount
                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                    }
                    Button("Tag Editor", systemImage: "tag") {
                        tagEditor.open()
                        openWindow(id: TagEditorModel.windowID)
                    }
                }
#else
#if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    sonoraAccount
                }
#endif
                if library.authorizationStatus == .authorized {
                    ToolbarItem(placement: .primaryAction) {
                        libraryMenu
                    }
                }

                ToolbarItem(placement: .secondaryAction) {
                    Button {
                        isShowingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
#endif
            }
            .navigationDestination(for: LibraryNavigationDestination.self) { destination in
                LibraryNavigationDestinationView(
                    destination: destination,
                    library: library,
                    player: player
                )
                .toolbar {
                    if history.canGoForward {
                        ToolbarItem(placement: .navigation) {
                            Button("Forward", systemImage: "chevron.forward", action: goForward)
                        }
                    }
                }
            }
        }
        .environmentObject(library)
        .environment(\.playerAccessoryHeight, bottomAccessoryHeight)
    }

#if os(iOS) || os(macOS)
    private func signIn() {
        guard let window = windowReader.view?.window else {
            missingWindow = true
            return
        }
        Task { await sonora.refresh(signingInFrom: window) }
    }

    private func onOpenSonora() {
        if sonora.connected {
            Task { await sonora.refresh() }
        } else if sonora.saved.isEmpty {
            signIn()
        } else {
            confirmReplacement = true
        }
    }
#endif

#if os(iOS) || os(macOS)
    @ViewBuilder private var sonoraAccount: some View {
        if needsSource {
            EmptyView()
        } else if sonora.isLoading {
            ProgressView().controlSize(.small).accessibilityLabel("Loading Sonora")
        } else if sonora.hasLibrary {
            Menu {
                if sonora.pi != nil {
                    Button(sonora.isDemo ? "Demo Pi" : "Raspberry Pi", systemImage: "hifispeaker") {
                        showPi = true
                    }
                }
                if !sonora.isDemo {
                    Button(sonora.connected ? "Refresh Sonora" : "Sign in to Sonora", action: onOpenSonora)
                }
                if library.authorizationStatus == .notDetermined {
                    Button("Connect Music Library") { Task { await library.requestAuthorization() } }
                } else if library.authorizationStatus == .denied {
                    Button("Allow Music Access…", action: AppSettingsOpener.open)
                }
                Divider()
                Text(sonora.storageSummary)
                if sonora.isDemo {
                    Button("Leave Demo") { Task { await sonora.disconnect() } }
                } else {
                    Button("Sign Out…", role: .destructive) { confirmSignOut = true }
                }
            } label: {
                Label(sonora.isDemo ? "Offline demo" : sonora.connected ? "Sonora" : "Offline", systemImage: "person.crop.circle")
            }
        } else {
            Button("Sign in to Sonora", systemImage: "waveform.circle", action: onOpenSonora)
                .labelStyle(.titleAndIcon)
                .help("Sign in with Clavis ID")
            Button("Try Offline Demo", systemImage: "play.rectangle") { Task { await sonora.tryDemo() } }
        }
    }

    private var canResumeMusic: Bool { resumesPlaybackOnLaunch && !sonora.isSelected }
#else
    private var canResumeMusic: Bool { resumesPlaybackOnLaunch }
#endif

    private func refreshLibrary() {
#if os(iOS) || os(macOS)
        if sonora.connected { Task { await sonora.refresh() } }
#endif
        Task {
            await library.loadLibrary()
            await player.restorePlaybackIfNeeded(
                from: library.songs,
                startsPlaying: canResumeMusic
            )
        }
    }

    private var libraryMenu: some View {
        MusicLibraryMenu(
            section: Binding(
                get: { library.section },
                set: { section in
                    if section != library.section { navigate(to: LibraryPage(section: section)) }
                }
            ),
            sortOption: $library.sortOption,
            isRefreshing: library.isLoading,
            player: player,
            onQuickSearch: quickSearch,
            onRevealSong: revealSong,
            onRefresh: refreshLibrary
        )
    }

    private func loadLibraryAndRestorePlayback() async {
        await library.loadIfAuthorized()
        await player.restorePlaybackIfNeeded(
            from: library.songs,
            startsPlaying: canResumeMusic
        )
    }

    private func updateSmartArtistGrouping() {
        library.configureSmartArtistGrouping(
            isEnabled: usesSmartArtistGrouping,
            separatorCharacters: smartArtistSeparatorCharacters
        )
    }

    private func openNowPlaying() {
#if os(macOS)
        openWindow(id: PlayerWindow.id)
#else
        isShowingNowPlaying = true
#endif
    }

    private func openArtist(for song: Song) {
        guard let artist = library.artist(containing: song) else {
            return
        }

        open(.artist(artist.id))
    }

    private func openAlbum(for song: Song) {
        guard let album = library.album(containing: song) else {
            return
        }

        open(.album(album.id))
    }

    private var currentPage: LibraryPage {
        LibraryPage(section: library.section, path: navigationPath, search: library.searchText)
    }

    private func resetNavigation() {
        history = LibraryHistory()
        navigationPath = []
        library.finishReveal()
    }

    private func apply(_ page: LibraryPage) {
        library.finishReveal()
        if library.section != page.section { library.section = page.section }
        if library.searchText != page.search { library.searchText = page.search }
        if navigationPath != page.path { navigationPath = page.path }
    }

    private func navigate(to page: LibraryPage, nativePop: Bool = false) {
        guard page != currentPage else { return }
        history.record(from: currentPage, to: page, nativePop: nativePop)
        apply(page)
    }

    private func goBack() {
        let page = currentPage
        if let prior = history.back(from: page) { apply(prior) }
    }

    private func goForward() {
        let page = currentPage
        if let next = history.forward(from: page) { apply(next) }
    }

    private func quickSearch() {
#if os(macOS)
        openWindow(id: QuickSearchView.windowID)
#else
        isShowingQuickSearch = true
#endif
    }

    private func revealSong() {
        guard let song = player.currentSong else { return }
        navigate(to: LibraryPage(section: .songs))
        library.requestReveal(song.id)
    }

    private func open(_ destination: LibraryNavigationDestination) {
        var next = currentPage
        if let index = navigationPath.lastIndex(of: destination) {
            next.path = Array(navigationPath.prefix(index + 1))
        } else {
            next.path.append(destination)
        }
        navigate(to: next)
    }

#if os(macOS)
    private func openRequestedMainWindowDestination() {
        guard let request = mainWindowNavigation.request else {
            return
        }

        switch request.action {
        case .open(let destination): open(destination)
        case .revealSong: revealSong()
        case .sonora:
            guard checkedSonoraSession, !sonora.isLoading, windowReader.view?.window != nil else { return }
            onOpenSonora()
        case .back: goBack()
        case .forward: goForward()
        }
        mainWindowNavigation.consume(request.id)
    }
#endif

    private func bottomAccessory(bottomSafeAreaInset: CGFloat) -> some View {
        NowPlayingBarContainer(
            player: player,
            bottomSafeAreaInset: bottomSafeAreaInset,
            onOpenDetails: openNowPlaying,
            onOpenArtist: openArtist,
            onOpenAlbum: openAlbum
        )
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { height in
            bottomAccessoryHeight = height
        }
    }

#if os(iOS)
    private func openArtistFromNowPlaying(_ song: Song) {
        guard let artist = library.artist(containing: song) else {
            return
        }

        closeNowPlayingAndOpen(.artist(artist.id))
    }

    private func openAlbumFromNowPlaying(_ song: Song) {
        guard let album = library.album(containing: song) else {
            return
        }

        closeNowPlayingAndOpen(.album(album.id))
    }

    private func closeNowPlayingAndOpen(_ destination: LibraryNavigationDestination) {
        pendingNowPlayingDestination = destination
        isShowingNowPlaying = false
    }

    private func openPendingNowPlayingDestination() {
        guard let destination = pendingNowPlayingDestination else {
            return
        }

        pendingNowPlayingDestination = nil
        open(destination)
    }
#endif
}

#if os(iOS)
/// The view belongs to the scene that initiated Clavis sign-in, even on iPad.
private struct SonoraWindowReader: UIViewRepresentable {
    final class Anchor { weak var view: UIView? }
    let anchor: Anchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        anchor.view = uiView
    }
}
#elseif os(macOS)
private struct SonoraWindowReader: NSViewRepresentable {
    final class Anchor { weak var view: NSView? }
    let anchor: Anchor
    let attached: () -> Void

    final class Reader: NSView {
        var attached: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor [weak self] in self?.attached?() }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        anchor.view = view
        view.attached = attached
        return view
    }

    func updateNSView(_ nsView: Reader, context: Context) {
        anchor.view = nsView
        nsView.attached = attached
    }
}
#endif

#Preview {
#if os(macOS)
    ContentView(
        player: MusicPlayerViewModel(),
        library: MusicLibraryViewModel(),
        mainWindowNavigation: MainWindowNavigation(),
        sonora: SonoraPlayer()
    )
    .environmentObject(ArtworkAccentTheme())
    .environmentObject(TagEditorModel())
#elseif os(iOS)
    ContentView(player: MusicPlayerViewModel(), library: MusicLibraryViewModel(), sonora: SonoraPlayer())
        .environmentObject(ArtworkAccentTheme())
#else
    ContentView(player: MusicPlayerViewModel(), library: MusicLibraryViewModel())
        .environmentObject(ArtworkAccentTheme())
#endif
}
