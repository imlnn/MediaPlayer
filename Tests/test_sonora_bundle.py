"""Exercise the bundle verifier without changing a signed app."""
from pathlib import Path
import importlib.util
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('verifier', Path(__file__).with_name('verify_sonora_bundle.py'))
verifier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verifier)


class CodeLayout(unittest.TestCase):
    def inspect(self, *, split, present, minos='26.0', mac=False):
        with tempfile.TemporaryDirectory() as root:
            base = Path(root) / 'Contents' if mac else Path(root)
            directory = base / 'MacOS' if mac else base
            directory.mkdir(parents=True, exist_ok=True)
            (base / 'Info.plist').write_bytes(plistlib.dumps({
                'CFBundleExecutable': 'Trackfold',
                'CFBundleIdentifier': 'me.mlnn.TrackfoldSonora',
                'CFBundleURLTypes': [{'CFBundleURLSchemes': ['me.mlnn.music']}],
                'UIBackgroundModes': ['audio']
            }))
            launcher = directory / 'Trackfold'
            image = directory / 'Trackfold.debug.dylib'
            launcher.touch()
            if present:
                image.touch()

            def run(args, **kwargs):
                if args[1] == 'otool':
                    self.assertEqual(args[-1], launcher)
                    return '\t@rpath/Trackfold.debug.dylib (compatibility version 1.0.0)' if split else ''
                if args[1] == 'nm':
                    self.assertEqual(args[-1], image if split else launcher)
                    return args[-1].read_bytes()
                if args[1] == 'swift-demangle':
                    return b''
                self.assertEqual(args[1], 'vtool')
                return '    minos ' + (minos if args[-1] == launcher else '26.0')

            with patch.object(sys, 'argv', ['check', root]), patch.object(verifier.subprocess, 'check_output', run):
                verifier.Bundle.setUpClass()
                verifier.Bundle('test_native_app').test_native_app()

    def test_launcher_minimum_is_checked_even_in_split_build(self):
        with self.assertRaisesRegex(AssertionError, '25.0'):
            self.inspect(split=True, present=True, minos='25.0')

    def test_linked_code_must_exist(self):
        with self.assertRaises(FileNotFoundError):
            self.inspect(split=True, present=False)

    def test_linked_image_and_unlinked_neighbour(self):
        for mac in (True, False):
            for split, present in [(False, False), (False, True), (True, True)]:
                with self.subTest(mac=mac, split=split, present=present):
                    self.inspect(split=split, present=present, mac=mac)
