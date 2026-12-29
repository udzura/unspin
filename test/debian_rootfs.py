"""Fast tests with synthetic members. Pass a pinned layer to also build real disks."""

import hashlib
import io
import os
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "examples/debian"))
import rootfs


class RootfsTest(unittest.TestCase):
    def adapt(self, *, extra=None, passwd=b"root:x:0:0::/:/bin/sh\n", group=b"root:x:0:\n", dash=True):
        source, output = io.BytesIO(), io.BytesIO()
        with tarfile.open(fileobj=source, mode="w:") as src:
            for path in "etc usr usr/bin usr/local usr/local/sbin usr/lib home dev sys run proc tmp root".split():
                entry = tarfile.TarInfo(path)
                entry.type = tarfile.DIRTYPE
                src.addfile(entry)
            for path, target in (("bin", "usr/bin"), ("usr/bin/sh", "dash")):
                entry = tarfile.TarInfo(path)
                entry.type, entry.linkname = tarfile.SYMTYPE, target
                src.addfile(entry)
            for path, data in (("etc/passwd", passwd), ("etc/group", group),
                               ("usr/bin/dash" if dash else None, b"dash"), (extra, b"reserved")):
                if path:
                    entry = tarfile.TarInfo(path)
                    entry.mode, entry.size = 0o755, len(data)
                    src.addfile(entry, io.BytesIO(data))
        source.seek(0)
        with tarfile.open(fileobj=source) as src, tarfile.open(fileobj=output, mode="w:") as dst:
            rootfs.adapt(src, dst)
        return output.getvalue()

    def test_metadata(self):
        data = self.adapt()
        self.assertEqual(data, self.adapt())
        with tarfile.open(fileobj=io.BytesIO(data)) as t:
            self.assertEqual(t.getmember("bin").linkname, "usr/bin")
            self.assertEqual(t.getmember("usr/bin/sh").linkname, "dash")
            self.assertTrue(t.getmember("data").isdir())
            user = t.getmember("home/user")
            self.assertEqual((user.uid, user.gid), (1000, 1000))
            self.assertIn(b"root:x:0:0", t.extractfile("etc/passwd").read())
            self.assertIn(b"user:x:1000:1000", t.extractfile("etc/passwd").read())
            self.assertIn(b"user:x:1000:", t.extractfile("etc/group").read())
            self.assertEqual(t.extractfile("usr/lib/kw-image").read().strip().decode(), rootfs.IMAGE)
            self.assertEqual(t.extractfile("usr/lib/kw-distro").read().strip().decode(), rootfs.DISTRO)

    def test_rejections(self):
        for path in rootfs.RESERVED:
            with self.assertRaisesRegex(ValueError, "reserved path: /" + path):
                self.adapt(extra=path)
        with self.assertRaisesRegex(ValueError, "conflict in etc/passwd"):
            self.adapt(passwd=b"other:x:1000:1000::/:/bin/sh\n")
        with self.assertRaisesRegex(ValueError, "conflict in etc/group"):
            self.adapt(group=b"user:x:7:\n")
        with self.assertRaisesRegex(ValueError, "missing executable /bin/sh"):
            self.adapt(dash=False)

    def test_bad_layer_cannot_replace_cached_image(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            disk = home / "fixtures" / rootfs.DISK
            disk.parent.mkdir()
            disk.write_bytes(b"existing")
            with self.assertRaisesRegex(ValueError, "layer SHA-256"):
                rootfs.build(disk, home)
            self.assertEqual(disk.read_bytes(), b"existing")

    @unittest.skipUnless(os.environ.get("DEBIAN_TARBALL"), "set DEBIAN_TARBALL to build twice")
    def test_disk(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            for _ in range(2):
                rootfs.build(Path(os.environ["DEBIAN_TARBALL"]), home)
                disk = home / "fixtures" / rootfs.DISK
                self.assertEqual(hashlib.sha256(disk.read_bytes()).hexdigest(), rootfs.ROOTFS_SHA256)


if __name__ == "__main__":
    unittest.main()
