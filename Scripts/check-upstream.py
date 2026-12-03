"""Stage candidates from stable upstream releases for the existing macOS build."""
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import tarfile
from urllib.request import urlopen


def fetch(url, limit):
    with urlopen(url, timeout=60) as response:
        data = response.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f"Oversized response from {url}")
    return data


def version(tag):
    if not re.fullmatch(r"v[0-9]+(?:\.[0-9]+)+", tag):
        raise ValueError(f"Unexpected stable tag: {tag}")
    return tuple(map(int, tag[1:].split(".")))


def stage(repo, component, current):
    release = json.loads(fetch(f"https://api.github.com/repos/{repo}/releases/latest", 512_000))
    tag = release["tag_name"]
    if version(tag) <= version(current):
        print(f"{component}: {current}", flush=True)
        return current

    vendor = Path("Vendor")
    current_manifest = vendor / f"{component}-{current}.sha256"
    required = {line.split(maxsplit=1)[1].removeprefix("./")
                for line in current_manifest.read_text().splitlines()}
    archive = fetch(f"https://codeload.github.com/{repo}/tar.gz/refs/tags/{tag}", 32_000_000)
    candidate = vendor / f"{component}-{tag}"
    candidate.mkdir()
    checksums = {}
    with tarfile.open(fileobj=io.BytesIO(archive), mode="r:gz") as sources:
        for item in sources:
            parts = PurePosixPath(item.name).parts
            if len(parts) < 2 or parts[0] in ("/", "..") or ".." in parts:
                continue
            path = PurePosixPath(*parts[1:])
            name = path.as_posix()
            include = name in required
            if component == "tg-ws-proxy":
                include |= path.parts[0] == "proxy" and path.suffix == ".py"
            if component == "zapret" and path.parts[0] == "tpws":
                supported = len(path.parts) == 2 or path.parts[1] in ("macos", "epoll-shim")
                include |= supported and path.suffix in (".c", ".h")
            if not include:
                continue
            if not item.isfile() or item.size > 4_000_000 or name in checksums:
                raise ValueError(f"Unexpected archive entry: {name}")
            with sources.extractfile(item) as source:
                data = source.read()
            output = candidate / name
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_bytes(data)
            checksums[name] = hashlib.sha256(data).hexdigest()
    missing = required - checksums.keys()
    if missing:
        raise ValueError(f"{repo} {tag} changed its source layout: {', '.join(sorted(missing))}")
    manifest = vendor / f"{component}-{tag}.sha256"
    manifest.write_text("".join(f"{digest}  {path}\n" for path, digest in sorted(checksums.items())))
    print(f"{component}: {current} -> {tag}", flush=True)
    return tag


def main():
    pins = dict(line.split("=", 1) for line in Path("Scripts/component-versions.sh").read_text().splitlines())
    zapret = stage("bol-van/zapret", "zapret", pins["ZAPRET_VERSION"])
    tg = stage("Flowseal/tg-ws-proxy", "tg-ws-proxy", pins["TG_VERSION"])
    if (zapret, tg) != (pins["ZAPRET_VERSION"], pins["TG_VERSION"]):
        Path("candidate-versions").write_text(f"KONTUR_ZAPRET_VERSION={zapret}\nKONTUR_TG_VERSION={tg}\n")


if __name__ == "__main__":
    main()
