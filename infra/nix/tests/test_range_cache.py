import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import range_cache

STORE_HASH = "1" * 32
FILE_HASH = "0" * 52
CACHE_INFO = "nix-cache-info"
NAR_INFO = f"{STORE_HASH}.narinfo"
NAR = f"nar/{FILE_HASH}.nar.zst"
NAR_BYTES = b"compressed NAR fixture"
CACHE_FILES = {
    CACHE_INFO: b"StoreDir: /nix/store\nWantMassQuery: 1\nPriority: 40\n",
    NAR_INFO: (
        f"StorePath: /nix/store/{STORE_HASH}-fixture\n"
        f"URL: {NAR}\n"
        "Compression: zstd\n"
        f"FileHash: sha256:{FILE_HASH}\n"
        f"FileSize: {len(NAR_BYTES)}\n"
        f"NarHash: sha256:{FILE_HASH}\n"
        "NarSize: 128\n"
        "References: \n"
        f"Sig: test-cache-1:{'A' * 86}==\n"
    ).encode(),
    NAR: NAR_BYTES,
}


class CacheArchiveTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.archive = self.root / "artifact.zip"

    def unpack(self, entries):
        cache = Path(tempfile.mkdtemp(dir=self.root))
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as artifact:
            for name, contents in entries:
                artifact.writestr(name, contents)
        range_cache.unpack(self.archive, cache)
        return cache

    def test_extracts_the_native_cache_with_or_without_a_directory_entry(self):
        for directories in ([], [("nar/", b"")]):
            with self.subTest(directories=directories):
                cache = self.unpack([*directories, *CACHE_FILES.items()])
                self.assertEqual(
                    {
                        path.relative_to(cache).as_posix(): path.read_bytes()
                        for path in cache.rglob("*")
                        if path.is_file()
                    },
                    CACHE_FILES,
                )

    def test_rejects_unsafe_and_unrecognized_names(self):
        escaped = self.root / "escaped"
        for name in (
            "../escaped",
            str(escaped),
            "nar/../escaped",
            "manifest.json",
            f"{'e' * 32}.narinfo",
            f"nar/{FILE_HASH[:-1]}.nar.zst",
        ):
            with self.subTest(name=name):
                with self.assertRaises(ValueError):
                    self.unpack([*CACHE_FILES.items(), (name, b"unexpected")])
                self.assertFalse(escaped.exists())

    def test_rejects_duplicate_members(self):
        with (
            self.assertWarnsRegex(UserWarning, "Duplicate name"),
            self.assertRaises(ValueError),
        ):
            self.unpack([*CACHE_FILES.items(), (NAR_INFO, CACHE_FILES[NAR_INFO])])

    def test_rejects_symlink_members(self):
        link = zipfile.ZipInfo(NAR)
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        with self.assertRaises(ValueError):
            self.unpack(
                [
                    (CACHE_INFO, CACHE_FILES[CACHE_INFO]),
                    (NAR_INFO, CACHE_FILES[NAR_INFO]),
                    (link, b"target"),
                ]
            )

    def test_rejects_missing_metadata(self):
        for missing in (CACHE_INFO, NAR_INFO):
            with self.subTest(missing=missing), self.assertRaises(ValueError):
                self.unpack(
                    (name, contents)
                    for name, contents in CACHE_FILES.items()
                    if name != missing
                )

    def test_rejects_oversized_metadata(self):
        for name in (CACHE_INFO, NAR_INFO):
            with self.subTest(name=name), self.assertRaises(ValueError):
                oversized = CACHE_FILES[name] + b"Comment: " + b"x" * 16384 + b"\n"
                self.unpack((CACHE_FILES | {name: oversized}).items())

    def test_rejects_invalid_narinfo_urls(self):
        valid = f"URL: {NAR}\n".encode()
        for urls in (
            b"URL: https://example.invalid/object.nar.zst\n",
            b"URL: nar/../escaped\n",
            f"URL: nar/{'1' * 52}.nar.zst\n".encode(),
            b"",
            valid * 2,
        ):
            with self.subTest(urls=urls), self.assertRaises(ValueError):
                metadata = CACHE_FILES[NAR_INFO].replace(valid, urls)
                self.unpack((CACHE_FILES | {NAR_INFO: metadata}).items())
