# Debian arm64 fixture

`./examples/debian/prepare` builds one read-only EROFS disk from the
[official trixie-slim arm64 layer](https://github.com/debuerreotype/docker-debian-artifacts/tree/5994ab615f09f401eef80676e152b497e2a7b3ba/trixie/slim/oci).
This example is specific to Debian 13.7. It does not resolve tags, apply
multiple layers or run a container entrypoint.

You need Python 3.9+, curl, tar, shasum and the build tools for erofs-utils
(C compiler, make, autoconf, automake, libtool and pkg-config).
On macOS install the Command Line Tools and `brew install autoconf automake libtool pkgconf`.
The script builds erofs-utils 1.9.4 from a checksum-pinned tarball with one
make job. To reuse local inputs set `MKFS_EROFS` to an absolute path to
that executable and `DEBIAN_TARBALL` to the original compressed layer.

The output is `$UNSPIN_HOME/fixtures/debian-trixie-slim-arm64.erofs`
(default home `~/.unspin`). Budget about 300 MiB of temporary space.
Use the same home for preparation and VM commands. No mount or sudo is needed.

The layer is checked before tar parsing. Its files stay inside tar streams.
The adapter preserves Debian's `/bin -> usr/bin` and dash, adds `user`
(UID/GID 1000), its home and `/data`, and records the boot identity in
`/usr/lib/kw-distro` and `/usr/lib/kw-image`. The login shell uses the
unkernel BusyBox in the lower mount. The kernel supplies `kwbox` and
`distro.cpio` supplies init, inittab and poweroff. Existing account or path
conflicts fail the build. The disk uses a fixed timestamp, UUID, block size
and label `kwroot`. Only the pinned output digest is published by rename.

Run `python3 test/debian_rootfs.py` from the repository root. Set
`DEBIAN_TARBALL` and `MKFS_EROFS` to include two full builds in the test.
