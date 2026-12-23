---
name: unspin
description: Run and troubleshoot Alpine Linux guests with the unspin CLI. Use for unspin projects or Ruby Unfiles, including guest commands, provisioning, file transfer, port forwarding, named instances, and snapshot forks for parallel work.
---

# Run an Alpine guest with unspin

## Identify the project and CLI

Run commands from the directory that owns the `Unfile` and `.unspin/`.
The CLI does not search parent directories. Check `command -v unspin`,
`unspin --help` and the value of `UNSPIN_VM`, if set.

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

## Choose where to work

Read `unspin ps --json` before selecting a name. Each row has `name`,
`template`, `state`, `from` and `ports`. Stopped instances still own their
names and may hold data. `status` exits successfully even for `stopped`.

| Goal | Action |
| --- | --- |
| Use an existing guest | For a running VM, go straight to `exec`. For a stopped VM, `unspin up --name NAME --quiet` cold boots it. Named forks keep their own boot settings. |
| Start fresh | Pick an unused instance name matching `[a-z0-9][a-z0-9_.-]{0,62}`. Use `unspin up --template TEMPLATE --name NAME --quiet`. Omitting the template selects `default` for a new VM. |
| Change provisioning, storage, shares or networking | Read [Unfile recipes](references/unfile.md) for templates, reconfiguration and automatic TCP ports. |
| Branch from a prepared environment or roll back | Read [snapshots and forks](references/snapshots.md). Use a fresh fork for independent work. Restore replaces the target's state, including persistent data. |

Use `--name` for `up` and named `fork`. Use `--target` on operations
against a VM, including `exec`, `cp`, `logs`, `snapshot`, `restore` and
`halt`. Explicit selectors override `UNSPIN_VM` for `up` and targeted
commands. Without either, they select `default`. Scope `UNSPIN_VM` to
one worker if used. `fork` ignores it. Identify guests by project and
instance name since forks can share a hostname and boot ID.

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

- Standard input defaults to empty. `-i` reads through EOF before sending.
  Output is buffered. Use `console` only for interactive work. One client
  can attach at a time. Ctrl+] detaches the shell and `exit` logs out.
- To upload, use `unspin cp --target check ./input.txt :/home/user/input.txt`.
  Supply two filenames, one absolute guest path with `:/`. Copy buffers
  one file as `user` and replaces the destination on success. It transfers
  contents only. Use a [read-only share](references/unfile.md) for a tree.

Collect results before stopping a guest. Track successful starts and halt
your temporary guests even if a later step fails, unless asked to leave
them running. A name collision does not give you ownership of that VM.
Leave other guests alone. For the sample, run
`unspin halt --target check` and confirm `stopped` with `unspin ps --json`.
Report the project, VM name, outcome, artifacts and any running resources.

`halt` (alias `stop`) syncs and powers off. `destroy` also removes the
instance's disk, logs and metadata. Use `destroy --target NAME --force`
only for authorized noninteractive deletion of that specific instance.
Snapshots survive both commands. Keep `.unspin/` private and out of Git.
