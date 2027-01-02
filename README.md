# unspin

Start an Alpine Linux guest from a Ruby `Unfile`. Attach to its serial
console, run commands over vsock and shut it down from the same directory.

[日本語の手順](docs/quickstart-ja.md) · [Example Unfile](examples/alpine/Unfile) · [Debian sample](examples/debian/README.md)

[Fluxpinel](https://github.com/matz/spinel/tree/fbb5236f9730096b16dae15beeb9824aa855dddf/fluxpinel)
loads the DSL and controls a background process. Spinel compiles the VM,
[wardite-unkernel](https://github.com/udzura/wardite-unkernel)
and [Wardite](https://github.com/udzura/wardite) into one
native executable. By default the guest runs the upstream
[unkernel](https://github.com/pithings/unkernel/releases/tag/v0.3.0-261211-8c60aa6)
Wasm kernel. Provisioning uses kwtty on vsock port 1022. Ordinary commands
use a resident guest agent. Both work without SSH or a guest network.

The [experimental Debian profile](docs/debian-ja.md) boots a pinned
trixie-slim arm64 layer as the VM root with a temporary writable overlay.
It requires a separate local disk build, disabled networking and no host
shares and the `default` kernel. Alpine remains the default for `init` and `prepare`.

## Install a macOS arm64 package

With Homebrew libffi, libslirp and openssl@3 installed, extract the release archive and
add its `bin` directory to PATH. Keep `libexec` next to `bin`.
`bin/unspin` embeds Fluxpinel, the Ruby controller, the example Unfile and
the agent skill.
It resolves `libexec/bin/unspin-vm` and `libexec/bin/kwnet` relative to
the installed executable, including when launched through a symlink.
The package also includes a static AArch64 Linux collector in
`libexec/guest/unspin-agent`. The controller runs the resident command service
as the ordinary Alpine user after provisioning. With restricted networking it
also starts a separate relay as guest root before provisioning or on restore.
The Alpine CA directory and wget helper are in `libexec/guest/capath.cpio`.
`libexec/guest/distro.cpio` contains the separate unkernel distro boot files.
No guest package installation is needed.
The project Unfile is still loaded at runtime.
Continue at [First boot](#first-boot). See the [build and Homebrew release
procedure](docs/distribution-ja.md) for packaging and verification.

## Setup

Tested on Apple Silicon macOS. You need a C compiler, make, git, curl,
`spin`, `spinel` and `fluxpinel`. If you already have those commands
from the tested Spinel revision, skip the toolchain build. A local checkout
of Spinel works without a system-wide install. Building the guest agent
requires Ruby with Prism and Zig (`brew install ruby zig` on macOS).
Linux builds can also use the Zig download pinned in unspin-images.

```sh
git clone https://github.com/matz/spinel.git spinel-unspin
cd spinel-unspin
git checkout fbb5236f9730096b16dae15beeb9824aa855dddf
make deps
make -j4 fluxpinel
export PATH="$PWD/bin:$PATH"
cd ..
```

```sh
git clone https://github.com/udzura/unspin.git
cd unspin
./script/setup
export PATH="$PWD/exe:$PATH"
```

The source CLI is `exe/unspin`. The setup script vendors the locked packages
and builds `build/bin/unspin-vm`, `build/guest/unspin-agent`,
`build/guest/capath.cpio` and `build/guest/distro.cpio`. The CA build uses Ruby with OpenSSL and tar to
read the SHA-256-verified Alpine aarch64 minirootfs. Set `ALPINE_TARBALL`
to the absolute path of a local copy to skip that download. The guest
sources and Spinel runtime are pinned under `packaging/`. To reuse the
matching Spinel checkout, set `SPINEL_DIR` to its absolute path.
Stop the guest before rerunning setup
after an upgrade. Keep both PATH entries in new shells. Neither the CLI
nor the running VM needs a separate CRuby install.

The development build tracks both runtimes on `main`. See [spin.lock](spin.lock)
for the exact commits used by setup. The package versions printed by
`build/bin/unspin-vm --version` can stay the same across commits.
After updating the lockfile, rerun `./script/setup`. It uses `spin tree --json`
to point `vendor/wardite` and `vendor/wardite-unkernel` at the selected
packages, even when older versions remain in `vendor/packages`. The packaged
CLI embeds the selected Ruby sources and needs no local vendor directory.
The next `unspin up` rebuilds the prepared kernel if the VM executable changed.

## Prepare the kernel

### Choose a kernel

All three Alpine kernels run on Wardite. Set `config.vm.kernel` in the
Unfile or `vm.kernel` inside a named template. Values can be symbols or
strings. Each template starts with `:default`.

| Kernel | Use | Limits |
| --- | --- | --- |
| `default` | Standard single-CPU kernel | Also used by the Debian sample |
| `smp` | Two guest CPUs, fixed | No `kwemu_jit`, snapshot, restore, `provision --snapshot` or `--fast-provision` |
| `ebpf` | Single-CPU kernel with [eBPF tracing](https://github.com/udzura/unspin-images/blob/07cac6e129012736f2be3ed56dcf5b6b406fbe30/docs/ebpf-roadmap.md) | Requires the matching local Wasm file |

```ruby
Unspin.configure do |config|
  config.vm.kernel = :default
  config.vm.template :parallel do |vm|
    vm.kernel = :smp
  end
end
```

```sh
unspin prepare --kernel smp
unspin up --template parallel --name jobs
unspin ps --json
unspin exec --target jobs -- cat /sys/devices/system/cpu/online
unspin restart --target jobs --kernel default
```

`prepare` uses `default` unless given `--kernel`. It reads no Unfile and
does not change a VM's selection. `up --kernel` and `restart --kernel`
override the template for that instance. A successful boot remembers the
override across `halt`, `up` and `restart`. Use `restart --kernel` to switch
a running VM. `validate --template parallel` shows the template's kernel,
while `ps` and `ps --json` show each instance's last successful selection.

The SMP host sets `SPINEL_WORKERS=2` for its own process automatically.
Leave your shell environment unchanged. Before setting the hostname or
running provisioners, unspin checks that `/sys/devices/system/cpu/online`
reports `0-1`. A failed read or a different CPU range stops startup.
Runtime statistics from `memory-inspect` cover CPU 0. Both CPUs use the
same 128 MiB of guest RAM.

For eBPF, point `UNSPIN_EBPF_KERNEL` at the matching
[unspin-images build](https://github.com/udzura/unspin-images/tree/07cac6e129012736f2be3ed56dcf5b6b406fbe30).
A source checkout also looks for `../unspin-images/dist/unkernel.wasm`
relative to the unspin checkout. The CLI verifies the pinned SHA-256 and
fails if the requested kernel is unavailable. An explicit path must pass
verification even when a cached copy exists.

```sh
export UNSPIN_EBPF_KERNEL=/absolute/path/to/unspin-images/dist/unkernel.wasm
unspin prepare --kernel ebpf
unspin up --kernel ebpf --name trace
unspin ps
```

### Shared image cache

For `default` and `smp`, the first `unspin up` downloads the pinned Wasm kernel and Alpine
image over HTTPS and checks both SHA-256 digests. It verifies the bundled
CA archive and appends it to the initramfs in a temporary compiler input.
Both downloads stay unchanged. Run `unspin prepare` or
`unspin prepare --kernel smp` after setup from any directory to do that
work ahead of time. Neither command requires an Unfile or starts a guest.

Images live in `~/.unspin/images/<release>/`. Projects share the prepared
kernel in `~/.unspin/cache/<build-key>/unkernel.wmir`. Set `UNSPIN_HOME` to
an absolute path to relocate both. Existing verified downloads from a source
checkout in `build/images` can seed the cache. Warm boots work offline.
Both commands reuse it while the kernel, CA archive revision, VM executable and prepared file
match their recorded SHA-256 digests. A missing, stale or damaged file is
rebuilt on the next boot or `prepare`. The VM executable includes the
compiler, so the same Wardite build prepares and runs the kernel.

### HTTPS with BusyBox wget

In fresh guests, `wget` finds a wrapper for Alpine's `ssl_client` on PATH.
OpenSSL looks up roots in `/usr/lib/unspin/certs` and `/etc/ssl/certs`
as needed. The directory contains the same roots as the stock Alpine
bundle. Certificate and hostname verification stay enabled.

Setting `SSL_CERT_FILE` or `SSL_CERT_DIR`, or changing the active CA
bundle, restores Alpine's usual selection rules. Other OpenSSL clients
keep their defaults. Changes to the archive invalidate prepared kernels
and provision caches. Restoring an existing named snapshot retains its
saved guest filesystem.

## First boot

Run project commands from the directory containing your Unfile.
`unspin up` and other commands that read the configuration look for
`Unfile`, `Unfile.rb`, and `unfile.rb` in that order. They load the first
exact match and ignore lowercase `unfile` without an extension.

Only use projects you trust. The Unfile executes Ruby on your **host**, including
when you run `validate`. Provisioning scripts execute in the **guest**.

```sh
mkdir -p ~/unspin-demo
cd ~/unspin-demo
unspin init
cat Unfile
unspin validate
unspin up
unspin status
unspin exec hostname
unspin console
```

During startup, `unspin up` shows the last five boot log lines in cyan on the
terminal. Use `NO_COLOR=1 unspin up` to keep the scrolling window without color.
Each new boot replaces `.unspin/boot.log` with the full, plain-text guest
boot log and startup progress. Use `tail -f .unspin/boot.log` to follow it.
Running `up` again while the VM is running leaves the log intact.

`unspin up --quiet` still saves the log and stays silent on success. Failures
include diagnostics and return a nonzero exit code. Provisioner output and
interactive console sessions stay out of the boot log.

The console opens at the Alpine user's shell. Try `id`, `uname -srm` and
`cat /home/user/welcome.txt`. Both of these options leave the VM running.

- Type `exit` at the login shell (or press **Ctrl+D** on an empty prompt)
  to log out. The next `unspin console` opens a fresh shell.
- Press **Ctrl+]** to detach and resume the same shell later.

Each VM accepts one console at a time. Back on the host, use `unspin provision`
to run the provisioners again, then `unspin halt` (or `unspin stop`) to
sync and power down.

## Run multiple instances in one project

Templates describe how to boot. Instances own the running process and
writable disk. Define them together in one `Unfile`.

```ruby
Unspin.configure do |config|
  config.vm.name = "devbox"
  config.vm.template :rails do |vm|
    vm.name = "web"
    vm.provision :shell, inline: "echo ready > /home/user/marker"
  end
  config.vm.template :worker do |vm|
    vm.name = "jobs"
    vm.persistent = false
  end
end
```

```sh
unspin validate
unspin up
unspin up --template rails --name foobar
unspin up --template rails --name other
unspin up --template worker --name queue
unspin ps
unspin ps --json
unspin exec --target foobar -- cat /home/user/marker
unspin halt --target foobar
unspin up --name foobar
unspin rm --target queue
```

- New instances and templates default to `default`. Direct `config.vm` settings
  and `template :default` configure the same VM template. Each other template
  starts with fresh Alpine defaults. `vm.name` is the guest hostname.
- Use 1–63 lowercase ASCII letters, digits, dots, underscores or hyphens,
  starting with a letter or digit. Template names must be unique.
  `validate` checks all templates. Use `validate --template rails` for one.
- `up --name NAME` remembers the template selected on the first successful
  boot. To change an instance's template, use a fresh name. `restart` and
  `provision` read the selected template from the current Unfile.
- Use `--target NAME` with `status`, `stats`, `memory-inspect`, `ports`, `exec`, `sudo`, `cp`, `console`, `logs`,
  `provision`, `restart`, `halt`, `stop`, `destroy`, `delete`, `rm`, `snapshot` and `restore`.
  For exec and sudo put the selector before the guest command. Set
  `UNSPIN_VM` per worker to select an instance without changing anyone
  else's target. Explicit `--name` or `--target` takes priority.
- `ps` lists running and stopped instances without loading the Unfile.
  Each named VM keeps its own lock, socket, logs and optional disk in
  `.unspin/vms/NAME/`. The default instance still uses `.unspin/` directly.
  Read-only shares can expose the same host files to several guests.

On macOS, Activity Monitor and `ps` show the project directory name and
instance name, for example `unspin-vm [myapp.foobar]`. The guest hostname
is unchanged. Activity Monitor uses a private Launch Services API. If it
is unavailable, the VM still starts and `ps` still shows the label.
Set `UNSPIN_ACTIVITY_MONITOR_NAMES=0` at startup to disable both labels
and skip registration. For a running VM, use
`UNSPIN_ACTIVITY_MONITOR_NAMES=0 unspin restart --target foobar`.

## Inspect guest resources

```sh
unspin stats
unspin stats --target web --json
unspin stats --watch
unspin stats --watch --json
```

Run this against a running instance. During startup unspin uploads a small
Spinel executable to the guest over vsock. The host reads the saved file back
and compares it byte for byte before making it executable. It starts one
resident collector as Alpine's ordinary user and removes the temporary file.
Each request uses a new host-only vsock stream to the same listener, including
after snapshot restore. The next request replaces a dead listener or refreshes
its credentials if the guest passwd or group file changed. No TCP listener or
network adapter is required. Each invocation compares two samples
roughly one second apart. It reads no Unfile and starts no VM.
With `--watch`, the last sample becomes the next baseline. Each update uses
one guest request. Press Ctrl+C to stop watching and leave the VM running.
Combine `--watch --json` for one flushed JSON object per line (NDJSON).

- CPU is the share of aggregate guest CPU time spent executing. Memory
  usage is MemTotal minus MemAvailable. These are guest metrics.
- Network rates exclude loopback. Block rates cover whole kwblk disks.
  Both use the actual elapsed guest time. PIDS excludes the collector.
- JSON includes `interval_seconds`, percentages, memory in bytes and rates
  in bytes per second. Missing or reset counters yield `null` (`-` in the
  table). With no non-loopback interface, the table shows `off` and
  `network.interfaces` is zero. Idle interfaces show zero traffic.

## Inspect VM runtime memory

```sh
unspin memory-inspect
unspin memory-inspect --target web --json
unspin memory-inspect --watch
unspin memory-inspect --target web --watch --json
```

This command shows the host VM process, guest Linux memory and Wardite
runtime counters together. The controller queries the running VM, samples
the host process, then runs `/bin/cat /proc/meminfo` once as the ordinary
guest user. It reads no Unfile and uploads no agent.

See the [field guide in Japanese](docs/memory-inspect-ja.md) for a sample
report, the corresponding JSON keys and which sizes overlap.

`--watch` prints the first sample immediately, then refreshes about once
per second. A terminal with room for the whole table redraws in place.
Pipes receive complete tables, or one flushed JSON object per line with
`--watch --json`. Ctrl+C stops the client and leaves the VM running.

JSON includes the instance `name`, a `guest` object and the four sections from
[`Session#memory_stats`](https://github.com/udzura/wardite-unkernel/blob/5a8b831c964a525a7adbb03b19803d3baf9c82a6/README.md#inspect-vm-memory).
Sizes are integer bytes. The table formats them in binary units.

- `kernel` covers guest-visible linear memory, prepared and pending functions,
  MIR bytecode, instructions, metadata, decoder buffers, WMIR and native code.
- `host` covers the initramfs, the read-only root image and the VM process.
- `guest` reports `total_bytes` and `available_bytes` from MemTotal and
  MemAvailable. Like `unspin stats`, it calculates `used_bytes` as their
  difference and `percent` as the used share of the total.
- `kwemu` reports generated code separately from shared kernel memory.
- `kwwasi` separates cached Wasm, MIR2 files on disk and worker samples.
  A worker's last exit sample can outlive the process.

By default, kwemu JIT and kwwasi are off. JSON reports
`kwemu.enabled: false` and `kwwasi: null`. Inspection does not enable them.

`host.process` measures the selected instance's `unspin-vm`. The controller
matches its own child by executable and, with WASI enabled, remembers the
VM PID before starting provisioners. This excludes the controller itself,
network helpers and WASI worker processes. A missing or ambiguous match
gives `null` and leaves the runtime counters available.

| Platform | Fields under `host.process` |
| --- | --- |
| macOS | `pid`, `phys_footprint_bytes` and `rss_bytes` from the kernel's process resource accounting. |
| Linux | `pid`, `rss_bytes` and `pss_bytes` from `/proc/<pid>/smaps_rollup`. If unavailable, use `VmRSS` from `status` and show `null` for missing PSS. |

RSS counts resident pages in full. PSS apportions shared pages between
processes. macOS accounts for physical footprint separately. The logical
runtime sizes can overlap these metrics. WMIR records are part of the
mapping and only some pages may be resident. Do not sum the rows.

Guest usage is inside the VM's linear memory. Linux can reserve some of
that memory, so MemTotal can be smaller than the linear memory size. The
readings are sequential. If MemAvailable is missing or invalid, the report
keeps the total and returns `null` for available, used and percent. A guest
command failure, a five-second timeout or a missing total gives `guest: null`
and leaves the host and runtime sections available.

## Reuse provisioning on new instances

Run `unspin up --fast-provision` in a trusted project to start a fresh
instance from the project's provision cache. With the `rails` template
above, use two unused names.

```sh
unspin up --fast-provision --template rails --name fast-a
unspin up --fast-provision --template rails --name fast-b --quiet
unspin logs --target fast-b
unspin exec --target fast-b -- cat /home/user/marker
unspin ps --json
unspin halt --target fast-a
unspin halt --target fast-b
```

- On a miss, a temporary VM runs the scripts once, syncs, saves and exits.
  Even this first launch restores the verified save into a new instance.
  Later launches with matching inputs skip the build. Concurrent launches
  for one key share the build. A first launch also pays the restore cost.
- Only the builder gets [setup network permissions](#restrict-outbound-tcp).
  Both a miss and a hit start the destination with the runtime policy.
  Changing either effective policy changes the cache key.
- The builder opens no forwarded ports. Each destination uses the current
  template's fixed or automatic bindings. Choose `host: :auto` for parallel
  services. Each VM owns its writable disk and RAM. The `from` field in
  `ps --json` identifies the source as `cache/<prefix>`. Check `logs` for
  a hit or miss and the inputs that changed. Invalid saves fail startup.
- A running name reports status. For a stopped instance, use ordinary
  `unspin up --name fast-a` to keep its disk or choose an unused name
  for another fast launch. Like a named fork, an instance created this
  way keeps its boot settings and skips provisioning on subsequent cold
  boots. With `persistent = false`, stopping loses all RAM-only changes.
- The key covers the VM, selected kernel and images, template, hostname, device and runtime
  settings, network policies, and the ordered scripts and their users.
  Declare indirect file dependencies inside the template, for example
  `vm.provision_cache.inputs = ["Gemfile.lock", "setup/version"]`.
  File contents and paths count. Share files separately if the guest
  needs them. Unspin cannot infer arbitrary environment changes, shared
  directory contents or remote updates. Use ordinary `up` with a fresh
  name if provisioning must run again.

Keep `.unspin/provision-cache/v1/` private. It is separate from named
snapshots and the prepared kernel. RAM and disks can contain secrets
and resume live jobs. Avoid reuse for builds with credentials or work
that cannot safely be duplicated. Only use trusted local cache entries.

## Provision a snapshot without a running instance

Use a trusted Unfile and an unused snapshot name. For example, with the
`rails` template above, build once and start two independent workers.

```sh
unspin provision --snapshot rails-ready --template rails
unspin fork rails-ready --name worker-a
unspin fork rails-ready --name worker-b
unspin exec --target worker-a -- cat /home/user/marker
unspin halt --target worker-a
unspin halt --target worker-b
```

Omit `--template` for `default`. The command boots a temporary guest with
a fresh disk if configured, runs the scripts once, syncs and shuts down
after capture. It keeps the template's NIC and records forwarding rules
without binding host ports. It ignores `UNSPIN_VM` and rejects `--target`.
Use `unspin provision --target NAME` to rerun scripts on a running VM.

The verified save appears in `unspin snapshots --long` with source
`provision`. Existing saves are never replaced. A failed script returns
its exit code and leaves the name available for a retry. Forks resume
without replaying the scripts. RAM and disk can contain credentials and
live processes, so keep the save private and finish external work first.

## Save a named instance and fork it

Snapshots belong to the project. Always supply a snapshot name, including
when using the default instance. With the `rails` template above, start
with an unused instance and snapshot name.

```sh
unspin up --template rails --name builder
unspin exec --target builder -- sh -c 'echo original > /dev/shm/key; sync'
unspin snapshot ready --target builder
unspin snapshots --long
unspin snapshots --json
unspin destroy --target builder --force

unspin fork ready --name agent-a
unspin fork ready --name agent-b
unspin exec --target agent-a -- sh -c 'echo edited > /dev/shm/key'
unspin exec --target agent-b -- cat /dev/shm/key  # original
unspin restore ready --target agent-a
unspin exec --target agent-a -- cat /dev/shm/key  # original
unspin ps
unspin halt --target agent-a
unspin halt --target agent-b
```

- `fork ready --name NAME` creates a new instance in this project and
  rejects an existing name, including a stopped VM. `fork ready` uses
  `default` if it is free. No new project or Unfile is needed.
- The fork keeps its own disk, guest hostname and device settings. Its
  `from` column identifies the snapshot. The fork survives deletion of the
  source instance, template or snapshot. Subsequent `up --name NAME` and
  `restart --target NAME` cold boot it without replaying provisioning.
  An explicit `provision` reads the current template from the Unfile.
- Each forwarded guest service gets a new automatic loopback port on a
  named fork. To replace that list, pass one or more `--forward HOST:GUEST`
  arguments. Restoring into a fork retains its own forwarding rules.
- `snapshots` shows name, source, template, kernel and size on a terminal. When
  piped, it still prints names alone. Use `--long` for the table or
  `--json` for records with `size_bytes` (manifest, memory and disk files).

## Save and restore the default instance

```sh
unspin up
unspin exec sh -c 'echo original > /dev/shm/key'
unspin snapshot baseline
unspin snapshots
unspin exec sh -c 'echo changed > /dev/shm/key'
unspin restore baseline
unspin exec cat /dev/shm/key  # original
```

A save briefly parks Linux tasks and leaves the source running. If a task
or device is busy, let the operation finish and retry. Use a fresh name
of 1–64 ASCII letters, digits, dots, underscores or hyphens, starting with
a letter or digit. Run `unspin snapshot --delete baseline` to remove a save.

**Restore discards changes made since the save**, including changes on
the target instance's persistent disk. Save them under another name first if
needed. Restore works when running or stopped and skips provisioning.
New saves include their resolved device settings and forwarding rules.
Restore and fork use those settings even if the Unfile changes or the
source disappears. Only use trusted saves. Their settings can activate
network access and read a shared host directory. The original share must
remain available. Older saves without origin information still require
a matching Unfile. An existing restore target must use the saved template
and kernel. Fork into a fresh name to keep the existing target. Forks
retain the saved kernel. Saves without a kernel field use `default`.
Regular instances read their template again on the next cold boot.
The CLI checks image identities and snapshot checksums before halting a
running VM. The replacement disk is installed only after the guest answers
a command. A failed startup can leave the project stopped.

The console shell, processes, RAM, guest listeners and disk state resume.
You can take a snapshot from a second terminal while `unspin exec` is
running. Once the command has received its input, a restored copy keeps
running independently. Only the original client receives output and exit
status from the source. Write results to guest files to use them in a fork.
Guest-local Unix sockets and loopback connections can continue when
both peers are inside the VM. Reconnect host clients and external
connections. Read-only shares still
refer to live host files. The same directory and open file identities
must remain available. Files modified outside the guest are not rolled back.

Each private `.unspin/snapshots/NAME/` holds `manifest.json`, `memory.bin`
and, for persistent guests, sparse disk extents in `disk.bin`. Treat this as
sensitive local data. Only restore snapshots you trust. Each save is
reusable and survives `halt` and `destroy`. Run `test/snapshot` from a
source build with networking enabled to exercise the full lifecycle.

## Fork a snapshot into a separate project

Use a positional directory instead of the flag to make a standalone copy.
The source VM can be running, stopped or already removed.

```sh
unspin fork baseline agent-1
unspin fork baseline agent-2
(cd agent-1 && unspin exec sh -c 'echo one > /dev/shm/key')
(cd agent-2 && unspin exec cat /dev/shm/key)  # original
(cd agent-1 && unspin halt)
(cd agent-2 && unspin halt)
```

Each directory has its own Unfile, default VM, control socket and writable storage.
The guest starts at the saved point, including its hostname and boot ID.
Changes to processes or files inside a fork stay local to it. Deleting the
source snapshot after startup leaves both forks usable. Use `snapshot`,
`restore` and `destroy` from inside each project as usual. An ordinary
`up` after a halt cold boots that project's disk.

Forks share the same read-only host directory if configured. The generated
Unfile uses its absolute path and omits provisioning and the original host
port bindings. For a networked guest listening on port 9000, use
`unspin fork baseline agent-3 --forward 18081:9000` to reach that instance
on 127.0.0.1 port 18081. Repeat `--forward` for other ports. A failed
startup leaves the new project and host log for diagnosis.

## Unfile

```ruby
Unspin.configure do |config|
  config.vm.name = "devbox"
  config.vm.image = "alpine"
  config.vm.gc_full_interval = 8
  config.vm.persistent = true
  config.vm.provision :shell, inline: "echo ready > /etc/demo-state"
  config.vm.provision :shell, path: "setup.sh", privileged: false, timeout: 1200
end
```

- The hostname defaults to `unspin`. Alpine supports all three
  [kernel profiles](#choose-a-kernel). The [Debian sample](docs/debian-ja.md)
  requires the default kernel.
- `gc_full_interval` sets how often Spinel runs a full collection on the host.
  The default is every 16 GC cycles. Use an integer from 1 to 4096, or `0`
  for adaptive scheduling. Set it per template and run `unspin restart`
  to apply changes to a running VM. `SPINEL_GC_FULL_INTERVAL` overrides the
  Unfile for that launch. Snapshots and forks keep the template value.
  Standalone `unspin prepare` uses the environment or the default.
- Set `config.vm.idle_gc = true` to allow an extra full collection when
  Linux is idle. It defaults to `false` per template. Restart the VM to
  apply changes. Snapshots and forks retain the setting. The VM waits for
  500 ms of quiet, at least 45 ms of timer budget and five seconds since
  it last observed a full GC. It collects at most once per idle period.
  Regular GC continues. Input arriving during collection may have to wait.
- Persistent storage is on by default. The default instance's disk is
  `.unspin/data.ext4`. Files under `/home/user` survive a clean restart.
  With `persistent = false` the VM leaves this disk detached.
- Provisioners run in order on each cold boot, using `/bin/sh -eu -s`.
  Supply one of `inline:` or `path:` (relative to the project). The default
  user is root. Set `privileged: false` for the Alpine user. Make scripts
  safe to run more than once. A failed step stops the sequence and returns
  its status. Failure during startup also powers down the guest.
- Each provisioner has 600 seconds (10 minutes) to finish. Use `timeout:`
  with a positive integer in seconds for a longer or shorter step. This
  applies to both `inline:` and `path:`, including snapshot builds and
  `unspin provision`. A timeout reports the step, exits with status 124
  and skips later steps. Changing only the timeout keeps an existing
  provision cache valid. It does not change the timeout for `unspin exec`.
- Use `vm.provision_cache.inputs = ["Gemfile.lock"]` to declare additional
  files that influence provisioning. Paths are relative to the project.
  The provision cache key includes their paths and contents. Declaring a
  file does not copy it to the guest or change ordinary cold boots.
- `up` on a running VM reports its status. `provision` reads the current
  scripts and leaves the VM running even on error. Restart for changes to
  the hostname or disk. `exec` passes individual arguments to a command as
  the Alpine user and returns stdout, stderr and its exit status.
- One background process per instance owns the console and vsock devices.
  Control traffic stays on a local Unix socket under `.unspin/` (mode 0700).
  Check `.unspin/host.log` for startup errors. Keep this directory out of git.
  Halt every VM before moving a project or working with its disks.

### Wardite integer instructions

By default, Wardite's interpreter batches integer instructions when running
the guest kernel. This works with both JITs off. To disable batching, run
`WARDITE_MIR_INTEGER_RUNS=0 unspin up`. For a running VM, use
`WARDITE_MIR_INTEGER_RUNS=0 unspin restart`. The setting is read at launch
and is not stored in snapshots. Separate kwwasi workers keep Wardite's
defaults.

### Enable the experimental kwemu JIT

```ruby
Unspin.configure do |config|
  config.vm.kwemu_jit = true
end
```

kwemu translates frequently executed AArch64 blocks into Wasm. Wardite
executes those blocks using the kernel's memory. Wardite's native MIR JIT
stays off. Compilation has a cost, so compare the same workload with the
option on and off.

The setting defaults to `false` per template. Apply edits with
`unspin restart`. Snapshots and forks keep the setting. Check
`kwemu.enabled`, `kwemu.compiled` and `kwemu.mir_bytecode_bytes` with
`unspin memory-inspect --json`.

### Run WASI commands with kwwasi

Set `config.vm.wasi = true` for a **trusted guest and trusted commands**.
This experimental service defaults to `false` per template. It runs
executable wasm32-wasi Preview 1 commands with a fresh host process
(`unspin-vm --wasi-worker`) for each invocation. File operations use the
guest's credentials, descriptors and filesystem over vsock. Networking
and the kwemu JIT are optional. The worker has resource limits and is
unsuitable for sandboxing untrusted modules.

The [WASI example](examples/wasi/Unfile) runs without a persistent disk.
With the source CLI on your PATH and Zig installed, try it from the
repository root. The command reads the guest's Alpine version.

```sh
cd examples/wasi
zig cc -target wasm32-wasi -mcpu=generic -O2 -s read-line.c -o read-line.wasm
unspin up
unspin cp read-line.wasm :/tmp/read-line.wasm
unspin exec -- chmod +x /tmp/read-line.wasm
unspin exec -- /tmp/read-line.wasm /etc/alpine-release
unspin memory-inspect --json
unspin halt
```

Check `kwwasi.workers.last_exit` after a command completes. Apply Unfile
changes with `unspin restart`. Snapshots and forks retain the setting.
Run active WASI commands again after restoring a snapshot. See the
[supported WASI profile](https://github.com/udzura/wardite-unkernel/blob/5a8b831c964a525a7adbb03b19803d3baf9c82a6/README.md#run-a-wasi-command-inside-linux)
for supported calls and worker limits.

### Cache repeated WASI commands

```ruby
Unspin.configure do |config|
  config.vm.wasi = true
  config.vm.wasi_cache = true
end
```

`wasi_cache` defaults to `false` and requires `wasi = true` in the same
template. Enable it only if you trust **all processes in the guest**.
The guest supplies file identities for reusing uploaded Wasm. The
controller keeps module bytes in memory and workers cache compiled MIR2
files in a temporary directory private to that VM. Each invocation still
gets a fresh worker.

With both options enabled in the WASI example, run the same command twice
before halting. Inspect `kwwasi.workers.last_exit.mir_cache_hit` after
each run. The first run creates a MIR2 file and the second can reuse it.
See `kwwasi.cache` for module and MIR2 counts and sizes. Very recent file
changes can delay upload reuse for two seconds.

Restarting, restoring or forking starts with empty caches. Snapshots save
the settings only. The kernel's prepared `unkernel.wmir` has a separate
lifetime and remains available across boots.

## Run commands and send input

```sh
printf 'one\ntwo\n' | unspin exec -i wc -l
unspin exec --user root id -u
unspin sudo id -u
unspin sudo -i sh -eu < setup.sh
```

`exec` defaults to the Alpine user. Pass `--user NAME` or `--user UID` to
select another guest account. `sudo` is shorthand for `exec --user root`
and only changes the guest identity. Options precede the command. Use `--`
to end option parsing. Arguments are literal. Standard input defaults to
empty. With `-i`, the CLI reads bytes through EOF before sending the request.
Input and output are buffered. Use `console` for interactive programs.

After provisioning, `up` starts the same unprivileged Spinel agent used by
`stats` and `ports`. This moves the transfer cost to boot. Each ordinary
`exec` gets a fresh child process with its own pipes, exit status and working
directory. Commands can run concurrently. Shell state is never shared.

`sudo`, explicit `--user`, copies, provisioning, stdin over 4 KiB and argv
blocks over 65,535 bytes keep using kwtty. The console keeps its serial
connection. If the agent cannot start, ordinary commands still work through
kwtty. If the connection drops after dispatch, check the guest before
retrying. The controller cannot tell whether the command succeeded and
never automatically runs it a second time.

## Inspect the VM

- `unspin logs` prints the full guest log of the last boot, even after halt.
  Use `unspin logs --host` for controller diagnostics across boots.
- `unspin doctor` checks the runtime, native helpers and cached checksums
  offline. Missing initial downloads are informational. A failed check
  returns a nonzero status. The command never evaluates the Unfile or
  starts a VM. Run `unspin prepare` to fetch or repair images.

## Restart or remove a project VM

`unspin restart` reads and validates the current Unfile, then syncs, stops
and boots the VM again. It also works when stopped. Add `--quiet` to silence
a successful restart. The data disk is kept and provisioning runs again.

`unspin halt` keeps the stopped instance in `unspin ps` so you can start it
again. To free its name, use `unspin rm --target NAME`. The commands
`rm`, `delete` and `destroy` are equivalent. They stop the VM if running,
permanently delete its disk, logs and metadata, and remove it from `ps`.

Back up any data you need first. Type `yes` to confirm or use `--force` in
automation. Deletion leaves snapshots, shared caches and other files intact
and does not evaluate the Unfile.

## IPv4 networking

Networking defaults to off. Set `config.vm.network :enabled` in a trusted
Unfile and boot again to give the guest outbound IPv4 through libslirp.
This can reach networks available to the host. The host loopback alias is
disabled. No SSH or networking is needed for exec or provisioning.

When migrating an Unfile, replace `config.vm.network = true` with
`config.vm.network :enabled`. Replace `config.vm.network = false` with
`config.vm.network :disabled` or omit the line. A `forward` rule now requires
`:enabled` or `:restricted`. Run `unspin validate` after
editing. Existing snapshots and detached instances keep their saved network
mode. For older saves that need the original Unfile, migrate that file first.

Both setup and runtime use libslirp. Remove any `via :vsock` lines from
development Unfiles. Rebuild snapshots or detached instances that saved a
vsock runtime policy. Unspin rejects those settings before replacing a
running VM. An explicit `via :slirp` still works and can be omitted.

`:disabled` takes no block. `:enabled` accepts a configuration block, but
interface naming and MTU overrides are unavailable. Use `:restricted`
for destination rules or to expose a service without outbound access.

The macOS package includes the kwnet helper. For a source build, install
libslirp 4.9 or later and pkg-config (on macOS, `brew install libslirp pkgconf`)
before setup, or run `script/build-network` afterwards. Run `test/network`
to check both the disabled default and the guest DHCP and DNS settings.
Run `test/network-backends` to exercise the [host backends](https://github.com/udzura/wardite-unkernel/blob/5a8b831c964a525a7adbb03b19803d3baf9c82a6/README.md#restrict-the-host-network-backend)
and the [DNS and TCP relay](https://github.com/udzura/wardite-unkernel/blob/5a8b831c964a525a7adbb03b19803d3baf9c82a6/README.md#resolve-approved-names-and-switch-transports)
against local servers. The guest agent relays DNS over vsock. The host assigns
virtual IPv4 addresses and checks each connection against the current policy.
The tests check NIC identity, deny retired addresses after restore and
verify explicit inbound forwarding.

### Restrict outbound TCP

```ruby
Unspin.configure do |config|
  config.vm.network :restricted do |net|
    net.allow "api.github.com", port: 443

    net.on_setup do |setup|
      setup.deny "api.github.com", port: 443
      setup.allow "rubygems.org", port: 443
      setup.allow "index.rubygems.org", port: 443
    end

    net.allow "github.com", port: 443
  end
end
```

Run `unspin validate`, then `unspin up --fast-provision --name worker`
with an unused name. With these rules, the temporary builder can reach
`github.com` and the two RubyGems hosts on port 443. The restored VM can
reach `github.com` and `api.github.com` on that port.

| Operation | Network policy |
| --- | --- |
| Temporary builder for `provision --snapshot NAME` or a fast cache miss | Top-level rules plus `on_setup` |
| Fast provision destination, fork or restore | Saved runtime rules |
| Ordinary `up`, including its provisioners | Top-level rules |
| `provision --target NAME` | Existing running policy |

- Match exact ASCII hostnames and TCP ports. Names are case insensitive.
  Setup inherits the complete top-level block, including later rules.
  An explicit `deny` in either applicable block wins in any order. Omit
  `on_setup` to use the same policy for both phases.
- Guest DNS on `127.0.0.53` returns virtual IPv4 addresses. The host
  checks each connection and rejects private or special-use upstream
  addresses. A retired name keeps its virtual IP reserved. A save closes
  active relay connections. Clients must reconnect after the save.
- Allow every required destination, including redirect targets. The
  relay does not inspect HTTP headers or TLS names. A shared endpoint
  could serve other domains. UDP services and IPv6 are unsupported.
  A snapshot lineage can use up to 223 names.

Run `test/restricted-network` for the CLI lifecycle and cache tests.

### Forward TCP ports

```ruby
Unspin.configure do |config|
  config.vm.network :restricted
  config.vm.forward guest: 3000, host: 8080
end
```

Connect to `127.0.0.1:8080` on the host. The guest service should listen on
its Ethernet address or `0.0.0.0:3000`. Empty `:restricted` blocks outbound
connections. Use `:enabled` if the service needs general outbound IPv4.
Fixed host ports must be distinct. A fixed-port bind error aborts startup
and releases earlier listeners.

Use `vm.forward guest: 3000, host: :auto` inside a template to run several
copies of the same service. Each rule gets a free loopback port at boot.
Use `unspin status --target foobar` or `unspin ps --json` to discover the
current mappings. The JSON `ports` array contains `[host, guest]` pairs.
After a restart or restore an automatic port can change. Stopped instances
report no bindings.

### Inspect guest listeners

```sh
unspin ports
unspin ports --target web --json
```

The command asks the running VM for its current IPv4 TCP listeners and
matches them against the host ports bound at boot, including `:auto` ports.
It shares the guest agent with `stats` and works without reading the Unfile.
It never connects to a service. A listening socket alone cannot confirm that
an application is healthy.

```text
HOST             GUEST           STATE
127.0.0.1:8080   0.0.0.0:3000    LISTEN
127.0.0.1:5432   127.0.0.1:5432  LOOPBACK ONLY
127.0.0.1:6379   6379            NOT LISTENING
-                0.0.0.0:9000    LISTEN
```

| State | Meaning |
| --- | --- |
| `LISTEN` | A listener matches the forwarding destination or accepts connections on all addresses. For an unforwarded port, a non-loopback listener exists. |
| `LOOPBACK ONLY` | All listeners on this port bind to guest loopback. Bind to the guest Ethernet address or `0.0.0.0` to receive forwarded traffic. |
| `NOT LISTENING` | No IPv4 TCP listener exists on this guest port. The guest column shows just the port number. |
| `ADDRESS MISMATCH` | A service listens on another address, such as a secondary interface, and misses the forwarding destination. |

Rows follow the forwarding rules. Guest ports with no forward come last
in port order, with `-` in the host column. Multiple local addresses for
the same guest port appear together. Without networking you can still see
services listening inside the guest.

JSON contains the instance `name` and a `ports` array. Each row has
`host_address` and `host_port` (both `null` without a forward), `guest_port`,
`listen_addresses` and `state` (`listening`, `loopback_only`, `not_listening`
or `address_mismatch`). An empty array is a successful result. A stopped VM
or an unreadable guest table returns a nonzero exit code.

## Share a directory

In the Unfile, use `config.vm.share "./src", "/mnt/host", readonly: true`
to mount one directory over 9P at boot, before provisioning. The guest path
defaults to `/mnt/host`. The guest sees ordinary files inside the selected
directory, including dotfiles. Use a dedicated directory without credentials
or VM state. Symlinks and special files are omitted. Guest caches may briefly
delay host edits. No guest network or SSH is needed.

## Copy a file

```sh
unspin cp ./hello.rb :/home/user/hello.rb
unspin cp :/home/user/result.txt ./result.txt
```

Prefix one absolute guest path with `:`. Copying runs as the Alpine user
over vsock and does not need a share. Specify a file name on both sides.
Files are buffered in memory and replaced on success. This command copies
contents only, without modes, ownership or directory trees.

## Use unspin with an AI agent

The [unspin skill](skills/unspin/SKILL.md) helps an agent select a VM,
run checks in Alpine, collect files and fork a snapshot for parallel work.
From the project directory, install the skill for both Codex and Claude
Code with a single command.

```sh
unspin install-skill
```

For all projects of the current user, run `unspin install-skill --global`
from any directory. Both modes copy the skill and its references.

| Scope | Codex | Claude Code |
| --- | --- | --- |
| Current project (default) | `.agents/skills/unspin/` | `.claude/skills/unspin/` |
| Current user (`--global`) | `~/.agents/skills/unspin/` | `~/.claude/skills/unspin/` |

Add `--agent codex` or `--agent claude-code` to either command to install
just one copy, e.g. `unspin install-skill --global --agent codex`.
Installation runs offline, needs no Node.js and neither loads an Unfile
nor starts a guest. The macOS package includes the skill, so no source
checkout is needed.

Running the command again leaves matching copies alone. It refuses to
overwrite a different copy or follow a symlink. To upgrade, review and
move aside the old skill directory first.

For an older CLI without `install-skill`, you can use a local checkout
of this repository with the skills CLI.

```sh
npx skills add /path/to/unspin --skill unspin --agent codex claude-code
```

If `unspin --help` lists `--name` and `--target`, try this Codex prompt
in a project with a trusted Unfile.

> Use $unspin to run a smoke test in a new Alpine VM and halt only that VM.

## Development

[ADR 0001](docs/adr/0001-unspin-audit.md) proposes a VM audit log (in Japanese).

On macOS, run `./script/test-macos` before pushing. It uses the existing
source build, runs `doctor` and the image preparation tests, then boots
and restarts a temporary VM to check process names and opt-out. Run
`./script/setup` first after changes to the VM or its dependencies.
The Activity Monitor checks need a local GUI session.

Pull requests and pushes to `main` run the guest suite on Linux arm64.
The macOS packaging workflow runs only on manual request.

Run `ruby test/kernel_options.rb` to check kernel selection and snapshot
compatibility without booting a guest, `ruby test/boot_log.rb` to check terminal rendering and
`ruby test/prepare.rb` to check shared kernel preparation. After setup, run
`./test/lifecycle` with Ruby 4.0 for the test driver. It boots real guests
in a temporary directory and checks boot logs, quiet mode, logout,
detachment, binary output, exit status, persistence and provisioning failures. The runtime still uses Fluxpinel and Spinel.

On macOS, run `ruby benchmark/alpine.rb` after setup to measure boot,
VM memory and guest commands. Each run uses a temporary project with
a fresh disk and prints one JSON record. `prepared_on_up` indicates whether
`up_ms` includes compilation. Run `./exe/unspin prepare` first to measure only
boots with a prepared kernel. See the
[measurements and comparison procedure](docs/wardite-alpine-ja.md).

The code is licensed under [Apache-2.0](LICENSE). Dependencies and downloaded
guest files retain their [upstream licenses](https://github.com/pithings/unkernel/blob/8c60aa603a3e57e385b2abc7217702faf9a6cf81/THIRD-PARTY.md).
