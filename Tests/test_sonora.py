"""Verify the iOS and macOS app configuration without a developer identity."""
from pathlib import Path
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
PROJECT = (ROOT / 'MediaPlayer.xcodeproj/project.pbxproj').read_text()


class SonoraIntegration(unittest.TestCase):
    def test_callback_and_background_audio(self):
        for sdk in ['iOS', 'macOS']:
            with self.subTest(sdk=sdk):
                info = plistlib.loads((ROOT / f'MediaPlayer/Info-{sdk}.plist').read_bytes())
                schemes = [url for item in info.get('CFBundleURLTypes', [])
                           for url in item.get('CFBundleURLSchemes', [])]
                self.assertEqual(schemes, ['me.mlnn.music'])
                if sdk == 'iOS':
                    self.assertIn('audio', info['UIBackgroundModes'])

    def test_link_listener(self):
        build_file, = (line for line in PROJECT.splitlines()
                       if 'SonoraKit in Frameworks' in line and 'PBXBuildFile' in line)
        self.assertNotIn('platformFilter = macos;', build_file)
        if 'platformFilters' in build_file:
            self.assertRegex(build_file, r'\bios\b')
            self.assertRegex(build_file, r'\bmacos\b')
        for sdk in ['IPHONEOS', 'MACOSX']:
            values = re.findall(sdk + r'_DEPLOYMENT_TARGET = ([\d.]+);', PROJECT)
            self.assertEqual(values[:2], ['26.0', '26.0'])

    def test_separate_identity(self):
        self.assertEqual(PROJECT.count('PRODUCT_BUNDLE_IDENTIFIER = me.mlnn.TrackfoldSonora;'), 2)
        self.assertNotRegex(PROJECT, r'DEVELOPMENT_TEAM = [A-Z0-9]+;')

    def test_audio_session(self):
        sources = '\n'.join(path.read_text() for path in (ROOT / 'MediaPlayer/Features/Sonora').glob('*.swift'))
        self.assertIn('AVAudioSession.sharedInstance()', sources)
        self.assertIn('setCategory(.playback', sources)
        self.assertIn('setActive(true)', sources)

    def test_mobile_library_wiring(self):
        view = (ROOT / 'MediaPlayer/App/ContentView.swift').read_text()
        with self.subTest("sign-in is anchored to the calling scene"):
            self.assertIn('signingInFrom: window', view)
            self.assertNotIn('UIApplication.shared.connectedScenes', view)
        with self.subTest("sign-in can replace local files only after confirmation"):
            self.assertIn('Sign In and Replace Downloads', view)
        with self.subTest("active source has dedicated playback controls"):
            self.assertIn('SonoraTransport(model: sonora, compact: true)', view)
        with self.subTest("navigation and source filters are shared"):
            self.assertIn('struct SharedLibraryView:', (ROOT / 'MediaPlayer/Features/Sonora/SonoraLibraryView.swift').read_text())
            self.assertNotIn('private var libraryRoot: some View {\n#if os(macOS)', view)

    def test_mac_shortcut_waits_for_the_library_window(self):
        app = (ROOT / 'MediaPlayer/App/MediaPlayerApp.swift').read_text()
        commands = (ROOT / 'MediaPlayer/Features/Player/Views/MacMiniPlayer.swift').read_text()
        view = (ROOT / 'MediaPlayer/App/ContentView.swift').read_text()
        self.assertNotIn('NSApp.mainWindow', app)
        self.assertIn('send(.sonora)', commands)
        self.assertIn('case .sonora:', view)
        self.assertIn('viewDidMoveToWindow', view)

    def test_quick_search_has_its_own_remote_presenter(self):
        # Quick search is itself a sheet on iOS, and a separate window on Mac.
        view = (ROOT / 'MediaPlayer/Features/Sonora/SonoraLibraryView.swift').read_text()
        results = view.split('private struct SharedResults: View {', 1)[1]
        self.assertIn('PiRemoteView(remote:', results)
        self.assertNotIn('sonora.piSelection =', results)
