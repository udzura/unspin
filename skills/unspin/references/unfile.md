# Configure the guest

Use one `Unspin.configure` block. Direct `config.vm` settings and
`template :default` configure the same template. Every other template
starts with fresh Alpine defaults. Put settings needed by a named
template inside its block.

## Boot three VMs from two templates

Use this complete `Unfile` in a fresh project. The `web` template gives
each VM its own persistent file, initialized only if missing. The
`worker` template runs without a data disk. Neither requires networking.

```ruby
Unspin.configure do |config|
  config.vm.template :web do |vm|
    vm.name = "frontend"
    vm.provision :shell, privileged: false,
      inline: "test -f /home/user/state || echo fresh > /home/user/state"
  end

  config.vm.template :worker do |vm|
    vm.name = "jobs"
    vm.persistent = false
  end
end
```

Defining a template creates no instances. Check that the three names
are free before starting them. Stop on an error and keep track of the
instances that started successfully.

```sh
unspin validate
unspin ps --json
unspin up --template web --name web-a --quiet
unspin exec --target web-a -- sh -ec 'echo changed > /home/user/state'
unspin up --template web --name web-b --quiet
unspin up --template worker --name job-1 --quiet
unspin ps --json
unspin exec --target web-a -- cat /home/user/state
unspin exec --target web-b -- cat /home/user/state
unspin exec --target job-1 -- hostname
```

Expect three running rows, two with `template` set to `web` and one
with `worker`. The last three commands print `changed`, `fresh` and
`jobs`. Both web instances have hostname `frontend`. To copy the changed
file and running processes from `web-a`, take a [snapshot and fork it](snapshots.md).

The first successful boot binds the instance name to its template.
After `unspin halt --target web-a`, `unspin up --name web-a --quiet`
reuses `web` and its disk. The file still reads `changed` because the
provisioner preserves existing files. Choose a fresh name to use another
template. When finished with the example, halt only the VMs you started.

```sh
unspin halt --target web-a
unspin halt --target web-b
unspin halt --target job-1
unspin ps --json
```

## Choose a kernel

Set `config.vm.kernel = :default`, `:smp` or `:ebpf`. Inside a template use
`vm.kernel`. The equivalent strings also work. All run on Wardite. The
default is a single CPU. Debian requires `default`.

Use `unspin up --name jobs --kernel smp` for two guest CPUs.
The VM host sets its own worker count. Leave `SPINEL_WORKERS` unchanged.
Startup requires `/sys/devices/system/cpu/online` to report `0-1` before
hostname setup and provisioning. SMP excludes `kwemu_jit`, snapshots,
restore, `provision --snapshot` and `--fast-provision`.

For `ebpf`, set `UNSPIN_EBPF_KERNEL` to the absolute path of the matching
`unspin-images/dist/unkernel.wasm` or use a sibling source checkout.
Check the pinned file with `unspin prepare --kernel ebpf`. A missing or
incorrect image fails the request. Check the build and path before retrying.

`up --kernel` and `restart --kernel` override the template and persist
after a successful boot. Check `unspin ps --json` for the recorded kernel.
Changing a running guest requires a restart. Confirm that interrupting
its work is acceptable before running `unspin restart --target jobs --kernel default`.

## Try the kwemu JIT

Set `config.vm.kwemu_jit = true` in the desired template to translate hot
AArch64 blocks into Wasm. The default is `false`. This is independent of
Wardite's native JIT. Check `kwemu.enabled` and `kwemu.compiled` with
`unspin memory-inspect --json`. Snapshots and forks retain the setting.

## Run a trusted WASI command

Only enable `config.vm.wasi = true` for trusted guests and modules.
The default is `false`. Executable wasm32-wasi Preview 1 commands use
host workers and the guest filesystem. Neither networking nor the kwemu
JIT is required. Use `unspin cp` to copy the module, then `unspin exec`
to set execute permission and run it. Check `kwwasi.workers.last_exit` in
`unspin memory-inspect --json`. Restore keeps the setting and drops active
worker connections.

For repeated commands, set `config.vm.wasi_cache = true` alongside
`config.vm.wasi = true` only when all guest processes are trusted.
It defaults to `false`. Check `kwwasi.cache` and
`kwwasi.workers.last_exit.mir_cache_hit`. Restart, restore and fork
start with empty per-VM Wasm and MIR2 caches.

## Test host files without giving the guest write access

In a fresh project, put the input files in a dedicated `src/` directory
beside the Unfile. This example checks a small `src/check.sh` with
Alpine's shell and copies the result back.

```ruby
Unspin.configure do |config|
  config.vm.template :checks do |vm|
    vm.name = "tester"
    vm.persistent = false
    vm.share "./src", "/mnt/host", readonly: true
    vm.provision :shell, privileged: false, inline: "test -r /mnt/host/check.sh"
  end
end
```

With a trusted `check.sh` that writes results to stdout and an unused
instance name and output path, run the following. Check the exit status
of each step and collect any needed artifacts before halting.

```sh
unspin validate --template checks
unspin up --template checks --name trial --quiet
unspin exec --target trial -- sh -ec 'cd /home/user && sh -eu /mnt/host/check.sh > report.txt'
unspin cp --target trial :/home/user/report.txt ./trial-report.txt
unspin halt --target trial
```

One read-only 9P share mounts before provisioning. The host directory
must exist and cannot itself be a symlink. The guest mount defaults to
`/mnt/host`. Dotfiles are visible. Exclude credentials, `.git` and
`.unspin` from the shared tree. Symlinks and special files are omitted.
Edits may appear after a short cache delay. For tools that write into
the source tree, copy the inputs into a guest working directory first.

## Configure or update a template

- Use unique template names. Template and instance names match
  `[a-z0-9][a-z0-9_.-]{0,62}`. `vm.name` is the hostname (default
  `unspin`), 1–63 ASCII letters, digits or hyphens with alphanumeric
  ends. Only `vm.image = "alpine"` is supported.
- Storage defaults to persistent. Use `/home/user` for files that should
  survive a clean reboot. `persistent = false` leaves the disk detached.
- Use `vm.provision :shell` with exactly one of `inline:` or
  `path: "setup.sh"` relative to the project. These scripts run in order
  in the guest under `/bin/sh -eu -s`, as root unless `privileged: false`.
  Each step gets 600 seconds. Set `timeout: 1200` for a 20-minute step.
  Use a positive integer in seconds. A timeout returns 124 and skips
  later steps. A timeout change alone does not invalidate the cache.
  Keep them repeatable. Check guest tool availability with `command -v`
  inside `sh` before assuming Bash, a language runtime or build tools.
- `unspin validate` checks all templates. `validate --template checks`
  selects one for validation, but the whole file still runs on the host.
- Ordinary cold boots run the provisioners. Repeating `up` while running
  does not apply changes. For scripts only, `unspin provision --target trial`
  reloads and runs them on a running guest. For hostname, disk, network
  or share changes, `unspin restart --target trial --quiet` reloads and
  cold boots. Check for running work before restarting. A failed step
  ends the sequence and returns its status. Failure during boot powers
  down the guest, while `provision --target trial` leaves it running.
  [Named forks](snapshots.md) have different cold boot behavior.

## Reach a guest service

IPv4 defaults to `vm.network :disabled`. To forward a service without
allowing outbound traffic, use `vm.network :restricted`. Add exact TCP
destinations only when needed. `:enabled` gives the guest outbound IPv4
via libslirp, including networks reachable by the host. Replace old
boolean assignments with the corresponding mode. Interface names and
MTU overrides are unsupported.

```ruby
vm.network :restricted do |net|
  net.allow "api.github.com", port: 443
  net.on_setup do |setup|
    setup.allow "rubygems.org", port: 443
    setup.deny "api.github.com", port: 443
  end
end
```

Only temporary builders for `provision --snapshot` and `up --fast-provision`
cache misses use `on_setup`. They inherit all top-level rules. Deny wins.
Both phases use libslirp. Ordinary `up` uses the top-level policy even
during provisioning. A running VM keeps its policy during `provision`.
Forks, restores and fast destinations use saved runtime permissions.
Allow redirect targets individually. The relay limits TCP destinations
without inspecting HTTP headers or TLS names.

For parallel services, add this rule inside the `web` template above.
Use `host: 18080` if a fixed port is required. Fixed host
ports must be distinct and available. Ports are integers from 1 to 65535.

```ruby
vm.network :restricted
vm.forward guest: 8080, host: :auto
```

For a new VM, run `unspin up --template web --name web-a --quiet`. For
an existing `web-a`, apply the rule on its next cold boot or restart.
Start the actual service inside the guest listening on `0.0.0.0:8080`
or the Ethernet address. For a background service, detach stdin and
redirect both output streams to a guest file so `exec` can return.
Check `unspin exec --target web-a -- netstat -lnt` for the listener.

Look up the current mapping with `unspin status --target web-a` or
`unspin ps --json`. Each `ports` entry is `[host, guest]`. With host
`jq` and a single mapping for an HTTP service on guest port 8080,
probe the expected route and check the response.

```sh
port=$(unspin ps --json | jq -er '
  .[] | select(.name == "web-a" and .state == "running")
  | .ports[] | select(.[1] == 8080) | .[0]
') && curl -q --noproxy '*' -fsS --max-time 5 "http://127.0.0.1:$port/"
```

An assigned port alone does not establish service readiness. Rediscover
automatic ports after each boot or restore. Stopped instances report
an empty list.
