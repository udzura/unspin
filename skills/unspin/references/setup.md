# Choose a CLI and diagnose failures

## Select the executable

- **Installed CLI.** On Apple Silicon macOS, the Homebrew formula is
  `udzura/tap/unspin`. The release archive needs Homebrew `libffi`,
  `libslirp` and `openssl@3`. Keep `bin` and `libexec` together. The
  controller and sample Unfile are embedded, so editing a checkout
  has no effect on the installed CLI.
- **Source checkout.** Use the checkout's `exe/unspin` with `fluxpinel`
  on PATH. If a build is needed, follow that checkout's
  [setup instructions](https://github.com/udzura/unspin#setup) with the
  Spinel revision in `packaging/spinel-revision`. With `spin`, `spinel`,
  `fluxpinel`, Git and the build tools available, run `./script/setup`
  at the repository root. It vendors dependencies and builds
  `build/bin/unspin-vm`. Check `build/compile.log` on compiler failure.
  Stop guests using the build before rebuilding it.

For a prepared source checkout, start at its root and use the same
executable throughout the task, including after changing directories.

```sh
export PATH="$PWD/exe:$PATH"
command -v unspin
unspin --help
unspin doctor
```

If an older build lacks instance support, `unspin status`, `unspin up`,
`unspin exec -- hostname` and `unspin halt` operate on the directory's
single VM. Use only the options shown by that build. Never drop a
requested instance selector to work around an unsupported option.

## Narrow down failures

| Symptom | What to check |
| --- | --- |
| Missing runtime or cache | `unspin doctor` runs offline without booting or loading an Unfile. Missing initial downloads are informational. Investigate `FAIL` lines. |
| Missing or corrupt images | `unspin prepare` needs no Unfile and starts no guest. It fetches pinned images as needed, checks SHA-256 and prepares the kernel. The first `up` does this too, even with guest networking off. |
| Cache unwritable | Set `UNSPIN_HOME` to a private, writable absolute path. This selects a cache for shared images and compiled kernels (normally under `~/.unspin`). Project state stays in place. |
| Missing network helper | A source build supports offline guests without `kwnet`. For enabled or restricted slirp networking, install libslirp 4.9+ and pkg-config, then run `./script/build-network` at the checkout root. A macOS package includes the helper. |
| Boot or provisioning failed | Inspect the failing command's stderr first. `unspin logs --target NAME` shows the latest boot, including after halt. `unspin logs --target NAME --host` shows controller diagnostics across boots. Provisioner output and console sessions stay out of the boot log. |
| No row in `ps` after a failed first boot | Instance metadata is published only after startup succeeds. Check the selected VM's logs directly with `logs`. |
| Busy lock or private directory error | Verify ownership and mode 0700 of the state directory, check concurrent starts, then recheck status. Leave locks and sockets under CLI control. |

Default state lives directly under `.unspin/`. Named state lives under
`.unspin/vms/NAME/`. Halt all guests in the project before moving it or
working with disks. Redact secrets when reporting diagnostics.
