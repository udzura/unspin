---
name: unspin
description: Run and troubleshoot Alpine Linux guests with the unspin CLI. Use for unspin projects or Ruby Unfiles, including guest commands, provisioning, file transfer, port forwarding, multiple templates and VM instances, and snapshot forks for parallel work.
---

# Run Alpine guests with unspin

A single `Unfile` can define multiple **templates**. Each template
describes how to boot one or more **instances** (VMs). Each instance
owns its process, logs and optional writable disk.

```text
Templates in one Unfile        Instances in the project
web    (hostname frontend) ─┬─ web-a
                            └─ web-b
worker (hostname jobs) ─────── job-1
default (implicit) ─────────── unused here
```

Use `--template web` to select the configuration, `--name web-a` to name
the instance and `--target web-a` to operate on it. Both web guests
report the same hostname (`vm.name`). Identify a VM by project and
instance name.

- The [Unfile recipes](references/unfile.md) show how to run these three
  VMs, provision them, share files and forward TCP ports.
- Use the [command reference](references/commands.md) to check flags,
  required VM state and side effects.

## Identify the project and CLI

Run commands from the project directory that owns `.unspin/`. Look for
`Unfile`, `Unfile.rb`, and `unfile.rb` in that order. The CLI loads the
first exact match in the current directory and ignores `unfile`.
Check `command -v unspin`, `unspin --help` and the value of `UNSPIN_VM`, if set.

Check for the commands **and flags** you need. Two builds reporting
`0.1.0` can have different capabilities. If `ps` or `--target` is absent,
use `status` for the directory's single guest. If the task requires named
instances or snapshots, select a build that supports the requested form.
See [setup and diagnostics](references/setup.md) for source builds,
package differences, image preparation and boot failures.

**An Unfile runs Ruby on the host**, even during `validate`. Inspect it
and the files it loads before trusting it. A template selector still
evaluates the file. For inspection without loading it, use `unspin doctor`,
`unspin ps --json`, `unspin status` or `unspin logs` as supported.
Do not run an untrusted Unfile to find out what it does.

## Choose between a fresh boot, a fork and a rollback

Read `unspin ps --json` before selecting a name. It lists instances,
including stopped ones that still own their names and may hold data.
Check the `kernel` column before a restart or restore. Wardite runs
`default`, `smp` (two CPUs) and `ebpf`. Use the [kernel selection guide](references/unfile.md#choose-a-kernel)
for per-instance overrides and the local eBPF image. SMP guests cannot
use snapshots, fast provisioning or the kwemu JIT.
Look in the Unfile for the full set of templates. `status` exits
successfully even for `stopped`.

| Goal | Example | What happens |
| --- | --- | --- |
| Use an existing VM | `unspin exec --target web-a -- hostname` | If stopped, first cold boot it with `unspin up --name web-a`. It retains its persistent disk. |
| Reuse a configuration | `unspin up --template web --name web-b` | With an unused name, boot a fresh VM and run the template's provisioners. Changes made inside `web-a` stay there. |
| Reuse provisioning | `unspin up --fast-provision --template web --name web-b` | Use a new name and a trusted, reusable setup. Verify the cache decision in `logs`. Check [cache inputs and limits](references/snapshots.md) first. |
| Copy a running environment | `unspin snapshot ready --target web-a` then `unspin fork ready --name web-c` | Resume saved RAM, processes and disk in a new VM. The source keeps running. Reuse the save for more forks. |
| Roll back a VM | `unspin restore ready --target web-a` | **Discard later changes** on the target, including persistent data. An existing target must use the saved template and kernel. |

`unspin prepare` caches shared images and compiles the kernel without
starting a VM. To reuse the results of provisioning, take a snapshot
after the guest is ready. Read [snapshots and forks](references/snapshots.md)
before resuming a save, especially for networked guests and live jobs.

Use `--name` for `up` and named `fork`. Use `--target` on operations
against a VM, including `exec`, `cp`, `logs`, `snapshot`, `restore` and
`halt`. Explicit selectors override `UNSPIN_VM` for `up` and targeted
commands. Without either, they select the `default` instance. Scope
`UNSPIN_VM` to one worker if used. `fork` ignores it. For an unused name,
`up` selects the `default` template unless given `--template`. For an
existing name, `up` remembers the template from the first successful boot.

## Run and verify a task

For a new project, run `unspin init` once in an empty directory and
review the generated `Unfile`. This smoke test uses the unmodified sample
and assumes `check` is free. Stop on a failed command. `--quiet` silences
successful startup while preserving the boot log and failure diagnostics.

```sh
unspin validate
unspin up --name check --quiet
unspin exec --target check -- hostname
unspin exec --target check -- cat /home/user/welcome.txt
```

Expect `alpine-demo` and `Hello from vsock!`. For an existing project,
verify its own expected result. The CLI returns guest stdout, stderr
and exit status. `exec` runs as Alpine's `user`. Use `--user NAME` or
`--user UID` when needed. `unspin sudo --target check -- id -u` runs as
guest root. These commands use vsock and need neither SSH nor guest IPv4.

Place CLI options **before** the command. Arguments after it are literal.
Use `sh -ec '...'` for guest-side expansion, pipelines or redirection.
For a multiline task, send a quoted here-document. For example, in the
sample VM with unused output paths, run this from the host.

```sh
unspin exec --target check -i -- sh -eu <<'SH'
cd /home/user
test -s welcome.txt
tr '[:lower:]' '[:upper:]' < welcome.txt > result.txt
SH
unspin cp --target check :/home/user/result.txt ./result.txt
grep -Fx 'HELLO FROM VSOCK!' ./result.txt
```

Standard input defaults to empty. `-i` reads through EOF before sending.
Output is buffered. Use `console` for interactive work, `cp` for one file
or a [read-only share](references/unfile.md) for a tree.

Collect results before stopping a guest. Track successful starts and halt
your temporary guests even if a later step fails, unless asked to leave
them running. A name collision does not give you ownership of that VM.
Leave other guests alone. For the sample, run
`unspin halt --target check` and confirm `stopped` with `unspin ps --json`.
Report the project, VM name, outcome, artifacts and any running resources.

`halt` (alias `stop`) syncs and powers off, keeping the instance in `ps`.
`destroy` (aliases `delete` and `rm`) also permanently removes the instance's
disk, logs and metadata, freeing its name. Use `--target NAME --force`
only for authorized noninteractive deletion of that specific instance.
Snapshots survive both commands. Keep `.unspin/` private and out of Git.
