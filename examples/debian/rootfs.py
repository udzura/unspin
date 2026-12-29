"""Build the one pinned Debian arm64 fixture. Never unpack it on the host."""

import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import uuid

LAYER = "247b26a4519187bec80e4b91bfca39d2882f58e608b9ac5a8d753f860823fad8"
IMAGE = hashlib.sha256(("unspin-debian-v1:" + LAYER).encode()).hexdigest()
DISTRO = "oci" + IMAGE[:24]
ROOTFS_SHA256 = "813a24fed9648498e620830757b5729ed2e02639c6dd082da1e433ee899a058c"
EPOCH = 1700000000
DISK = "debian-trixie-slim-arm64.erofs"
RESERVED = ("usr/lib/kw", "usr/lib/kw-base", "usr/lib/kw-image", "usr/lib/kw-distro",
            "usr/local/sbin/kw-init", "usr/local/sbin/poweroff", "usr/bin/kwbox",
            "etc/inittab", "home/user", "data")


def account(src, member, line):
    if not member.isfile():
        raise ValueError(f"expected regular {member.name}")
    original = src.extractfile(member).read()
    for row in original.splitlines():
        parts = row.split(b":")
        if len(parts) < 3 or parts[0] == b"user" or int(parts[2]) == 1000:
            raise ValueError(f"user or ID 1000 conflict in {member.name}")
    return original.rstrip(b"\n") + b"\n" + line + b"\n"


def adapt(src, dst):
    members = {m.name: m for m in src}
    for path in RESERVED:
        if path in members:
            raise ValueError(f"reserved path: /{path}")
    for path in ("etc", "usr", "usr/bin", "usr/local", "usr/local/sbin", "usr/lib",
                 "home", "dev", "sys", "run", "proc", "tmp", "root"):
        if path not in members or not members[path].isdir():
            raise ValueError(f"expected directory: /{path}")
    for path, target in (("bin", "usr/bin"), ("usr/bin/sh", "dash")):
        link = members.get(path)
        if not link or not link.issym() or link.linkname != target:
            raise ValueError(f"expected /{path} -> {target} for /bin/sh")
    shell = members.get("usr/bin/dash")
    if not shell or not shell.isfile() or not shell.mode & 0o111:
        raise ValueError("missing executable /bin/sh (dash)")

    additions = {
        "etc/passwd": account(src, members["etc/passwd"],
                              b"user:x:1000:1000:unspin:/home/user:/run/kw-lower/bin/sh"),
        "etc/group": account(src, members["etc/group"], b"user:x:1000:"),
        "usr/lib/kw-distro": (DISTRO + "\n").encode(),
        "usr/lib/kw-image": (IMAGE + "\n").encode(),
    }
    for path, member in members.items():
        if path not in additions:
            dst.addfile(member, src.extractfile(member) if member.isfile() else None)
    for path, data in additions.items():
        entry = tarfile.TarInfo(path)
        entry.mtime, entry.mode, entry.size = EPOCH, 0o644, len(data)
        dst.addfile(entry, io.BytesIO(data))
    for path, owner in (("home/user", 1000), ("data", 0)):
        entry = tarfile.TarInfo(path)
        entry.mtime, entry.mode, entry.type = EPOCH, 0o755, tarfile.DIRTYPE
        entry.uid = entry.gid = owner
        dst.addfile(entry)


def build(source, home):
    layer = source.read_bytes()
    if hashlib.sha256(layer).hexdigest() != LAYER:
        raise ValueError("unexpected Debian layer SHA-256")
    directory = home / "fixtures"
    for path in (home, directory):
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
        stat = path.lstat()
        if path.is_symlink() or stat.st_uid != os.getuid() or stat.st_mode & 0o022:
            raise ValueError(f"unsafe cache directory: {path}")
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        tree, image = Path(tmp) / "root.tar", Path(tmp) / DISK
        with tarfile.open(fileobj=io.BytesIO(layer), mode="r:gz") as src, \
                tarfile.open(tree, mode="w:", format=tarfile.PAX_FORMAT) as dst:
            adapt(src, dst)
        subprocess.run([os.environ.get("MKFS_EROFS", "mkfs.erofs"), "--quiet",
                        "-b4096", "--tar=f", "-L", "kwroot", "-U", str(uuid.UUID(IMAGE[:32], version=4)),
                        "-T", str(EPOCH), "--mkfs-time", "--preserve-mtime", image, tree],
                       check=True)
        digest = hashlib.sha256(image.read_bytes()).hexdigest()
        if digest != ROOTFS_SHA256:
            raise ValueError(f"unexpected rootfs SHA-256 {digest}, use the pinned mkfs.erofs")
        image.chmod(0o600)
        image.replace(directory / DISK)
        print(digest, directory / DISK)


if __name__ == "__main__":
    try:
        build(Path(sys.argv[1]), Path(os.environ.get("UNSPIN_HOME", "~/.unspin")).expanduser().absolute())
    except (OSError, ValueError, KeyError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit(f"Debian rootfs: {error}")
