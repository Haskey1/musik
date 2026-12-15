import base64
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from mutagen.flac import Picture
from mutagen.mp4 import MP4Cover

from musik.scanner.tags import read_tags


class MorningArtworkTests(unittest.TestCase):
    def test_embedded_artwork(self):
        picture = Picture()
        picture.data = b"cover"
        block = base64.b64encode(picture.write()).decode()
        for tags in ({"metadata_block_picture": ["bad", block]}, {"covr": [MP4Cover(b"cover")]}):
            with self.subTest(tags=tags), patch("musik.scanner.tags.MutagenFile",
                                                return_value=SimpleNamespace(tags=tags)):
                self.assertEqual(read_tags(Path("sample.opus")).artwork_bytes, b"cover")
