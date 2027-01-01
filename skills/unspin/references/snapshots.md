# Save once and branch work

Use `unspin ps --json` and `unspin snapshots --json` in the **source
project** to identify the VM, existing destinations and saved states.
Snapshots are project-wide. Each row has `name`, `source`, `template`, `kernel` and
`size_bytes`. Use `--long` for a table. Plain `snapshots` prints only
names when piped. Choose a fresh save name matching
`[A-Za-z0-9][A-Za-z0-9_.-]{0,63}`, even for the default guest.

SMP does not support snapshots, restore or fast provisioning. Forks use
the saved kernel. An existing restore target must match it. Legacy saves
use `default`. The provision cache separates `default` and `ebpf`.

Use only trusted saves. Restore and fork resume processes, outbound
networking and access to shared host files as configured at save time.
Pause jobs with external side effects before duplicating them. Legacy
saves without origin metadata can evaluate the matching Unfile on the
host. RAM and disk contents under `.unspin/snapshots/` can include secrets.

## Reuse provisioning automatically

Check `unspin --help` for `--fast-provision`. With a trusted template and
unused instance names, use `unspin up --fast-provision --template web --name web-a`
and repeat with `--name web-b`. A miss builds a private snapshot. Both
instances resume the same guest state with independent disks and current
port rules. Use automatic ports for parallel workers. Check `unspin logs
--target web-b` and `unspin ps --json` for a hit and a `cache/` source.
An invalid entry fails startup. The store under `.unspin/provision-cache/`
is independent of named saves and can contain secrets or live processes.

Use `vm.provision_cache.inputs = ["Gemfile.lock"]` for indirect file
dependencies. Sharing the directory alone does not track changes. Use
ordinary `up` with a new name for a fresh run when remote dependencies or
environment changes are untracked. A stopped fast instance uses ordinary
`up` with its saved settings and skips provisioning. RAM-only state is lost
at shutdown, including the initial setup if `persistent = false`.

## Build from provisioners alone

If a trusted template already performs all setup, use
`unspin provision --snapshot baseline --template web` with an unused
name. Omit `--template web` for the default template. This uses a fresh
temporary VM and leaves existing disks and host ports alone. Check
`unspin snapshots --json` for source `provision`, then fork the save.
A failed script returns its status and publishes no save. Do not add
`--target` or run provisioners again after forking.

## Make two independent workers

In a trusted sample project with unused names, prepare the common state
once. With an existing running builder, skip `up` and check its actual
preconditions. Substitute the real setup and readiness check for the
marker below.

```sh
unspin up --name builder --quiet
unspin exec --target builder -- sh -ec 'echo ready > /dev/shm/marker && sync'
unspin snapshot baseline --target builder
unspin snapshots --json
unspin fork baseline --name agent-a
unspin fork baseline --name agent-b
unspin ps --json
unspin exec --target agent-a -- sh -ec 'echo changed > /dev/shm/marker'
unspin exec --target agent-a -- cat /dev/shm/marker
unspin exec --target agent-b -- cat /dev/shm/marker
```

Check that `baseline` names `builder` as source and the two running
forks have `from: "baseline"`. Expect `changed` on A and `ready` on B.
The source stays running. A save briefly parks guest tasks. If busy,
let pending I/O finish, run guest `sync`, check for an existing save
and retry once. Inspect diagnostics if the failure persists.

## Pick the destination

| Operation | Destination and later boots | TCP forwarding |
| --- | --- | --- |
| `unspin fork baseline --name agent-c` | Starts a new VM here. Even stopped names are taken. A bare `fork baseline` selects `default` if free. The fork owns its disk and saved settings. Later `up` or `restart` cold boots without provisioning. Explicit `provision` needs the current template. | Each saved guest port gets a new automatic loopback port. |
| `unspin fork baseline work-copy` | Creates a new directory with its own Unfile and running `default`. The generated file omits provisioners. Work inside that directory, e.g. `(cd work-copy && unspin exec --target default -- hostname)`. | No original bindings are carried over. |
| `unspin restore baseline --target agent-a` | Replaces a running or stopped target. An existing target must use the same template and kernel. An ordinary VM reads its current template again on the next cold boot. | An existing named fork keeps its forwarding policy. Otherwise the saved rules apply. |

For either fork form, repeated `--forward HOST:GUEST` options replace
the whole list, e.g. `--forward 18081:8080` on a network-enabled save.
Use numbers here. Re-read `ps --json` after starting or restoring.

**Restore discards later changes, including persistent disk changes.**
Use it only when rollback of that target is intended. Preserve needed
work first. For the sample rollback above, verify `ready` on A and
confirm B is still running. Check status and logs on failure because
startup failure can leave the target stopped.

## What resumes

- Both fork and restore resume RAM, listeners and the saved disk if
  attached. They skip provisioning. Current saves carry their settings
  even if the source disappears. After `halt`, `up` cold boots the VM.
  Use the saved state again if you need the original live processes.
- A second client can save during `exec` once input has reached the
  guest. Only the source client receives the original stdout and exit
  status. Write results to guest files for each worker to collect.
- Reconnect external and host clients. A read-only share still exposes
  live host files. Keep its path and any open files available. A rollback
  does not rewind them.

For the sample, halt each temporary VM with `unspin halt --target NAME`
after collecting results. The save remains reusable even after instance
destruction. `unspin snapshot --delete baseline` permanently removes that
project-wide save without confirmation. Use only for intended deletion.
