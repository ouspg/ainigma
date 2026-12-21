"""Consume a signed file binary cache without extending daemon trust."""

import re
import shutil
import stat
import tempfile
import zipfile
from pathlib import Path

from range_release import MAX_CACHE_BYTES, STATE, download_cache, run

BASE32 = "[0-9abcdfghijklmnpqrsvwxyz]"
INFO = re.compile(BASE32 + r"{32}\.narinfo")
NAR = re.compile("nar/" + BASE32 + r"{52}\.nar\.zst")


def unpack(archive: Path, cache: Path):
    (cache / "nar").mkdir()
    with zipfile.ZipFile(archive) as source:
        entries = source.infolist()
        names = set(source.namelist())
        if (
            len(entries) != len(names)
            or len(entries) > 256
            or sum(entry.file_size for entry in entries) > MAX_CACHE_BYTES
            or "nix-cache-info" not in names
            or not any(INFO.fullmatch(name) for name in names)
        ):
            raise ValueError("Invalid cache archive")
        for entry in entries:
            name = entry.filename
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if name == "nar/" and not entry.file_size and kind in (0, stat.S_IFDIR):
                continue
            if kind not in (0, stat.S_IFREG):
                raise ValueError("Expected regular cache file")
            if NAR.fullmatch(name):
                with source.open(entry) as src, (cache / name).open("xb") as dst:
                    shutil.copyfileobj(src, dst)
                continue
            if entry.file_size > 16384 or not (
                INFO.fullmatch(name) or name == "nix-cache-info"
            ):
                raise ValueError("Unexpected cache metadata")
            data = source.read(entry)
            if INFO.fullmatch(name):
                # Signatures cover the NAR hash and references, not the download URL.
                urls = re.findall(r"^URL: (.*)$", data.decode(), re.MULTILINE)
                if len(urls) != 1 or not NAR.fullmatch(urls[0]) or urls[0] not in names:
                    raise ValueError("Invalid NAR location")
            (cache / name).write_bytes(data)


def restore(sha, inputs, public_key):
    with tempfile.TemporaryDirectory(dir=STATE) as directory:
        archive = Path(directory) / "artifact.zip"
        cache = Path(directory) / "cache"
        cache.mkdir()
        download_cache(sha, archive)
        unpack(archive, cache)
        # Nix inherently trusts content-addressed paths. The release link farm
        # must be the input-addressed output of the locally evaluated derivation.
        info = cache / (Path(inputs).name[:32] + ".narinfo")
        fields = info.read_text().splitlines()
        if f"StorePath: {inputs}" not in fields or any(
            line.startswith("CA:") for line in fields
        ):
            raise ValueError("Unexpected release root")
        run(
            "nix",
            "store",
            "verify",
            "--store",
            cache.as_uri(),
            "--all",
            "--no-contents",
            "--sigs-needed",
            "1",
            "--option",
            "trusted-public-keys",
            public_key,
            timeout=120,
        )
        # Request only the locally evaluated output. No derivation can build here.
        run(
            "nix-store",
            "--realise",
            inputs,
            "--add-root",
            str(STATE / "candidate-inputs"),
            "--option",
            "extra-substituters",
            cache.as_uri(),
            "--option",
            "extra-trusted-public-keys",
            public_key,
            "--option",
            "require-sigs",
            "true",
            "--max-jobs",
            "0",
            timeout=900,
        )
