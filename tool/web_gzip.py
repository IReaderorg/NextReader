"""Build optional transfer variants for known Flutter scripts and local renderers."""
import gzip
import re
from hashlib import sha256
from pathlib import Path

from owned_files import atomic_bytes, directory, plain

# Only bundled assets with fixed, public names. Never enumerate extra web files.
RENDERERS = {
    "canvaskit": "canvaskit/",
    "chromium": "canvaskit/chromium/",
    "webparagraph": "canvaskit/webparagraph/",
}
SCRIPTS = ("main.dart.js", "flutter_bootstrap.js", "flutter.js")
ASSETS = SCRIPTS + tuple(base + name for base in RENDERERS.values()
                         for name in ("canvaskit.js", "canvaskit.wasm"))
SHELL = ("index.html", "flutter_bootstrap.js", "main.dart.js")
OPTIONAL = ("assets/AssetManifest.bin.json", "assets/FontManifest.json")
MAX_SOURCE = 32 * 1024**2
MAX_GZIP = 8 * 1024**2
OWNER = b"nextreader.web.gzip.v1"


def asset(root: Path, name: str):
    """Read one bounded, plain bundle member. The caller selects a constant name."""
    if name not in ASSETS + SHELL + OPTIONAL:
        raise ValueError
    path = root
    *parents, filename = name.split("/")
    for part in ("app", "build", "web", *parents):
        if not plain(path := path / part, directory=True):
            return None
    path = path / filename
    if not plain(path):
        return None
    size = path.stat().st_size
    if not 0 < size <= MAX_SOURCE:
        raise ValueError
    with path.open("rb") as stream:
        raw = stream.read(size + 1)
    if len(raw) != size:
        raise ValueError
    return raw


def _header(digest, encoded):
    return b" ".join((OWNER, digest, sha256(encoded).hexdigest().encode("ascii"))) + b"\n"


def _prepare(root, name, path, digest):
    if plain(path):
        size = path.stat().st_size
        with path.open("rb") as source:
            header = source.readline(256)
            if not re.fullmatch(re.escape(OWNER) + rb" [a-f0-9]{64} [a-f0-9]{64}\n", header):
                return
            if len(header) < size <= MAX_GZIP + len(header):
                previous = source.read(size - len(header) + 1)
                if header == _header(digest, previous):
                    return
    raw = asset(root, name)
    if raw is None or len(raw) < 1024 or sha256(raw).hexdigest().encode("ascii") != digest:
        return
    encoded = gzip.compress(raw, compresslevel=6, mtime=0)
    if len(encoded) > MAX_GZIP or len(encoded) >= len(raw):
        return
    atomic_bytes(path, _header(digest, encoded), encoded)


def prepare(root: Path, digests: dict[str, bytes]):
    """Use hashes collected by the existing build check under the web lease."""
    try:
        cache = directory(root, ".local", "build", "web-gzip")
    except (OSError, ValueError):
        return
    for name in ASSETS:
        if name in digests:
            try:
                path = cache / (name.replace("/", "-") + ".nrgz")
                _prepare(root, name, path, digests[name].hex().encode("ascii"))
            except (OSError, ValueError):
                # Inaccessible, oversized and aliased inputs never disable identity.
                continue
