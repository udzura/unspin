# unspin command reference

These are independent host commands. Check `unspin --help` for available
options and `unspin --version` for the build's version. Run project
commands in the project directory. Examples use the
[web template and web-a instance](unfile.md).

## Prepare and validate

None of these commands starts or requires a running VM.

| Example | Effect |
| --- | --- |
| `unspin doctor` | Check the runtime, helpers and cache offline. A failed check returns nonzero. Missing first downloads are informational. |
| `unspin prepare [--kernel default\|smp\|ebpf]` | Prepare the selected Wardite kernel ahead of time. Defaults to `default` and ignores the Unfile. The first boot also prepares its kernel. |
| `unspin init` | Create a sample Unfile in the current directory. Refuse to overwrite an existing file. |
| `unspin install-skill` | Copy the skill into the current project's Codex and Claude Code skill directories. No Unfile or network needed. |
| `unspin install-skill --global` | Install for the current user under `~/.agents/skills/unspin/` and `~/.claude/skills/unspin/`. In either scope, use `--agent codex` or `--agent claude-code` for one agent. Different existing copies are preserved. |
| `unspin validate` | Execute the **trusted Unfile on the host** and validate all templates. The printed provisioner count is for `default`. |
| `unspin validate --template web` | Validate the selected template and report its image, kernel and provisioner count. The whole Unfile still executes. |

## Inspect and diagnose

These commands do not evaluate the Unfile. Live metrics and ports require a running instance.
Use [setup and diagnostics](setup.md) for cache, helper or startup failures.

| Example | What to read |
| --- | --- |
| `unspin ps --json` | Running and stopped instances with `name`, `template`, `kernel`, `state`, `from` and `ports` (host/guest pairs). Omit `--json` for a table. |
| `unspin ports --target web-a [--json]` | Match live TCP forwards with guest IPv4 listeners without connecting. A missing host mapping is shown as `-`. Also works with networking off. |
| `unspin stats --target web-a [--json] [--watch]` | Sample guest CPU, memory, network, block I/O and process count on a running VM. No project code is evaluated. Use `--watch --json` for one JSON object per line until interrupted. |
| `unspin memory-inspect --target web-a [--json] [--watch]` | Inspect the VM process (RSS plus macOS footprint or Linux PSS), guest memory and logical runtime sizes. Each sample runs `/bin/cat /proc/meminfo` in the guest. Use `--watch --json` for one JSON object per sample. |
| `unspin status --target web-a` | Running hostname and port mappings, or `stopped`. A missing instance also reports `stopped` with exit code 0. Check `ps` for existence. |
| `unspin logs --target web-a` | Last boot log, replaced on each boot. Get provisioner output from the command that ran it. |
| `unspin logs --target web-a --host` | Controller diagnostics across boots. Use this after a failed start even if the VM never appeared in `ps`. |

## Manage one VM

Use `--name` with `up` and `--target` with the other commands in this section.
Each overrides `UNSPIN_VM`, which defaults to `default`. Ordinary `up`,
`restart` and `provision` read the trusted Unfile. Named forks use their
saved boot settings for `up` and `restart` and skip automatic provisioning.
Both commands accept `--kernel default|smp|ebpf`. See [kernel selection](unfile.md#choose-a-kernel)
for override persistence and SMP restrictions.

| Example | VM state before | Effect |
| --- | --- | --- |
| `unspin up --template web --name web-a --quiet` | Unused name | Boot and provision a new VM. Omit `--template` for the default template. `--quiet` suppresses output on success. |
| `unspin up --fast-provision --template web --name web-b` | Unused name | Build once if needed and restore into a private VM. A running name reports status. Use ordinary `up` for a stopped name. Check `logs` for the decision. |
| `unspin up --name web-a` | Stopped or running | Cold boot with the recorded template and any persistent disk. If already running, report status without reapplying changes. |
| `unspin provision --snapshot ready --template web` | No instance required | Run provisioners once in a fresh temporary VM and save it. No host ports are bound. Omit `--template` for `default`. Ignores `UNSPIN_VM` and rejects `--target`. |
| `unspin provision --target web-a` | Running | Rerun the template's scripts in order. The first failure stops the sequence and leaves the VM running. During startup a provisioner failure powers it down. |
| `unspin restart --target web-a --quiet` | Existing, running or stopped | Cold boot with the disk retained. This interrupts running work and applies changes to an ordinary VM's boot configuration. |
| `unspin halt --target web-a` | Running or stopped | Sync and power off. Already stopped is a success. `unspin stop --target web-a` is equivalent. |
| `unspin rm --target web-a` | Running or stopped | Stop and permanently delete this VM's disk, metadata and logs. The name leaves `ps` and can be reused. Snapshots remain. Confirm with `yes` at a terminal. Use `--force` only for authorized noninteractive deletion. `delete` and `destroy` are equivalent. |

## Run a command or transfer a file

All require a **running** guest. Place CLI options before the guest
command. `--` ends option parsing. Arguments pass through literally.
Use a quoted `sh -ec '...'` for expansion or redirection inside the VM.
The CLI returns the guest command's stdout, stderr and exit status.

| Example | Effect |
| --- | --- |
| `unspin exec --target web-a -- id -un` | Run as Alpine's `user`. Select another account by name or UID, e.g. `unspin exec --target web-a --user 1000 -- id -u`. |
| `unspin exec --target web-a -i -- wc -l < ./input.txt` | Forward host input. Stdin is empty by default. With `-i`, the CLI reads through EOF before sending. Output is buffered. |
| `unspin sudo --target web-a -- id -u` | Run as guest root, equivalent to `exec --user root`. Use `unspin sudo --target web-a -i -- sh -eu < ./setup.sh` for a trusted script. |
| `unspin console --target web-a` | Attach one interactive client. Ctrl+] detaches and preserves the shell. `exit` logs out. Both leave the VM running. |
| `unspin cp --target web-a ./input.txt :/home/user/input.txt` | Upload a single file as `user`. Supply both filenames and prefix the absolute guest path with `:/`. |
| `unspin cp --target web-a :/home/user/input.txt ./output.txt` | Download a file. Both directions buffer the contents and replace the destination on success. Modes and ownership are not copied. |

## Save, branch or restore

Snapshots belong to the project. Use trusted saves only. A fork or
restore can resume processes, network access and host shares. For a
networked save, repeat `--forward HOST:GUEST` on `fork` to replace its
port mappings. See [snapshots and forks](snapshots.md) for defaults
and live commands.

| Example | Required state | Effect |
| --- | --- | --- |
| `unspin snapshot ready --target web-a` | Running source, unused save name | Briefly park tasks, save RAM and any attached disk, then leave the source running. |
| `unspin snapshots --json` | Any | List saves with source, template, kernel and size. Use `--long` for a table even when piped. |
| `unspin fork ready --name web-c` | Trusted save, unused instance name | Start an independent copy here. A stopped instance still occupies its name. `fork` ignores `UNSPIN_VM`. |
| `unspin fork ready work-copy` | Trusted save, absent directory | Create a separate project and start its `default` VM. Use either a directory or `--name`. |
| `unspin restore ready --target web-a` | Trusted save, same template and kernel if the target exists | Resume the save on a running or stopped target. **Replaces the target's current state, including persistent data.** |
| `unspin snapshot --delete ready` | Existing save | Permanently delete the project-wide save without confirmation. No VM selector applies. |
