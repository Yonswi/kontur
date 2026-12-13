"""Reduce the size of a verified Telegram runtime before signing the app."""

import argparse
from pathlib import Path
import py_compile
import subprocess
import sys
import tempfile
import zipfile


def startup_modules(root):
    # Profile imports in a clean interpreter, without opening a listener or reading user settings.
    probe = """
import sys
sys.path.insert(0, sys.argv[1])
import proxy.tg_ws_proxy
for module in tuple(sys.modules.values()):
    if path := getattr(module, "__file__", None):
        print(path)
"""
    paths = subprocess.check_output(
        [sys.executable, "-I", "-S", "-B", "-c", probe, root / "Modules"], text=True
    )
    return {Path(path).resolve() for path in paths.splitlines() if path.endswith(".py")}


def pack_standard_library(stdlib, destination, startup):
    sources = []
    for entry in sorted(stdlib.iterdir()):
        if entry.is_dir():
            files = sorted(path for path in entry.rglob("*") if path.is_file())
            # Packages with data files keep their normal filesystem layout.
            if all(path.suffix == ".py" for path in files):
                sources.extend(files)
        elif entry.suffix == ".py":
            sources.append(entry)

    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        compiled = str(Path(temp) / "module.pyc")
        archive_path = Path(temp) / destination.name
        with zipfile.ZipFile(archive_path, "w") as archive:
            for source in sources:
                name = source.relative_to(stdlib).as_posix()
                archive.writestr(zipfile.ZipInfo(name), source.read_bytes(), zipfile.ZIP_DEFLATED, compresslevel=9)
                # Lazy imports can load their original source. Only ship bytecode for hot imports.
                if source.resolve() not in startup:
                    continue
                py_compile.compile(
                    str(source), cfile=compiled, dfile=name, doraise=True,
                    invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH,
                )
                archive.writestr(zipfile.ZipInfo(name + "c"), Path(compiled).read_bytes(),
                                 zipfile.ZIP_DEFLATED, compresslevel=9)
        archive_path.replace(destination)

    for source in sources:
        source.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", type=Path)
    root = parser.parse_args().runtime
    library = root / "Python/lib"
    destination = library / "python312.zip"
    if destination.exists():
        parser.error("runtime is already compacted")
    # Keep exported symbols for cryptography's Python extension and for support tooling.
    for executable in (
        root / "Python/bin/python3.12",
        root / "Modules/cryptography/hazmat/bindings/_rust.abi3.so",
    ):
        subprocess.run(["/usr/bin/strip", "-Sx", executable], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", executable], check=True)
    pack_standard_library(library / "python3.12", destination, startup_modules(root))


if __name__ == "__main__":
    main()
