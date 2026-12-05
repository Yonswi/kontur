"""Copy only files listed in a dependency manifest."""
import hashlib
import stat
import sys
import tarfile
import zipfile
from pathlib import Path


def copy_tree(manifest, source, destination, archive_prefix=None):
    source = source.resolve()
    wheel = archive_prefix == "--wheel"
    if wheel:
        archive = zipfile.ZipFile(source)
    elif archive_prefix is not None:
        archive = tarfile.open(source, "r:gz")
    else:
        archive = None
    try:
        for line in manifest.read_text().splitlines():
            if not line or line.startswith("#"):
                continue
            digest, relative = line.split("  ", 1)
            path = Path(relative)
            if path.is_absolute() or ".." in path.parts:
                raise ValueError(f"Invalid manifest entry: {relative}")
            if archive is None:
                origin = source / path
                if origin.is_symlink() or not origin.is_file() or source not in origin.resolve().parents:
                    raise ValueError(f"Missing or unsafe dependency file: {relative}")
                content, mode = origin.read_bytes(), origin.stat().st_mode
            elif wheel:
                member = archive.getinfo(relative)
                mode = member.external_attr >> 16
                if member.is_dir() or stat.S_ISLNK(mode) or member.file_size > 64 * 1024 * 1024:
                    raise ValueError(f"Unexpected wheel member: {relative}")
                content = archive.read(member)
            else:
                member = archive.getmember(f"{archive_prefix}/{relative}")
                if not member.isfile() or member.size > 64 * 1024 * 1024:
                    raise ValueError(f"Unexpected archive member: {relative}")
                with archive.extractfile(member) as payload:
                    content = payload.read()
                mode = member.mode
            if hashlib.sha256(content).hexdigest() != digest:
                raise ValueError(f"Unexpected dependency content: {relative}")
            target = destination / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content)
            target.chmod(0o755 if mode & 0o111 else 0o644)
    finally:
        if archive is not None:
            archive.close()


if __name__ == "__main__":
    manifest, source, destination = map(Path, sys.argv[1:4])
    copy_tree(manifest, source, destination, *sys.argv[4:])
