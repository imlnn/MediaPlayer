"""Inspect a Debug app bundle after building Trackfold for Mac, iPhone or Simulator."""
import plistlib
from pathlib import Path
import subprocess
import sys
import unittest


class Bundle(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        bundle = Path(sys.argv[1])
        cls.mac = (bundle/'Contents').is_dir()
        base = bundle/'Contents' if cls.mac else bundle
        cls.info = plistlib.loads((base/'Info.plist').read_bytes())
        cls.launcher = (base/'MacOS' if cls.mac else base)/cls.info['CFBundleExecutable']
        cls.binary = cls.launcher
        # Xcode can place Debug code in an image linked by a small launcher.
        links = subprocess.check_output(['xcrun', 'otool', '-L', cls.binary], text=True)
        dylib = cls.binary.name + '.debug.dylib'
        if any(line.strip().startswith('@rpath/' + dylib + ' ') for line in links.splitlines()):
            cls.binary = cls.binary.with_name(dylib)
        symbols = subprocess.check_output(['xcrun','nm','-U',cls.binary])
        cls.symbols = subprocess.check_output(['xcrun','swift-demangle'],input=symbols).decode()

    def test_native_app(self):
        self.assertEqual(self.info['CFBundleIdentifier'], 'me.mlnn.TrackfoldSonora')
        info = subprocess.check_output(['xcrun','vtool','-show-build',self.launcher],text=True)
        self.assertRegex(info, r'(?m)^\s+minos 26\.0$')
        if not self.mac:
            self.assertIn('audio',self.info['UIBackgroundModes'])
        self.assertIn('me.mlnn.music',self.info['CFBundleURLTypes'][0]['CFBundleURLSchemes'])

    def test_library_and_player(self):
        for symbol in ['SharedLibraryView.body', 'SonoraTransport.body', 'SonoraPlayer.refresh',
                       'SonoraOfflineStore.save', 'SonoraPlayer.download', 'SonoraClient.signIn']:
            with self.subTest(symbol=symbol):
                self.assertTrue(symbol in self.symbols, f'Missing {symbol}')
        if not self.mac:
            self.assertTrue('SonoraWindowReader' in self.symbols)
            self.assertTrue('AVAudioSession' in self.symbols)

    def test_system_playback(self):
        imports = subprocess.check_output(['xcrun', 'nm', '-u', self.binary], text=True)
        for symbol in ['MPMediaItemPropertyTitle', 'MPMediaItemPropertyArtwork',
                       'MPNowPlayingInfoPropertyElapsedPlaybackTime',
                       'MPRemoteCommandCenter' if self.mac else 'MPNowPlayingSession']:
            with self.subTest(symbol=symbol):
                self.assertTrue(symbol in imports, f'No system playback link for {symbol}')

    def test_quick_search_includes_both_sources(self):
        self.assertTrue('SharedQuickSearch.body' in self.symbols, 'Quick Search cannot show S3 tracks')


if __name__ == '__main__':
    unittest.main(argv=[sys.argv[0]], verbosity=2)
