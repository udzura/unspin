# Configure the guest

Use one `Unspin.configure` block. Direct `config.vm` settings and
`template :default` configure the same template. Every other template
starts with fresh Alpine defaults. Put settings needed by a named
template inside its block.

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
  Keep them repeatable. Check guest tool availability with `command -v`
  inside `sh` before assuming Bash, a language runtime or build tools.
- `unspin validate` checks all templates. `validate --template checks`
  selects one for validation, but the whole file still runs on the host.
  The first successful `up` records the template. Pick a new instance
  name to switch templates.
- Ordinary cold boots run the provisioners. Repeating `up` while running
  does not apply changes. For scripts only, `unspin provision --target trial`
  reloads and runs them on a running guest. For hostname, disk, network
  or share changes, `unspin restart --target trial --quiet` reloads and
  cold boots. Check for running work before restarting. A failed step
  ends the sequence and returns its status. Failure during boot powers
  down the guest, while explicit `provision` leaves it running.
  [Named forks](snapshots.md) have different cold boot behavior.

## Reach a guest service

IPv4 is off by default. Enable `vm.network = true` only when the task
needs outbound access. A TCP forward also enables outbound IPv4 via
libslirp, including access to networks reachable by the host. An explicit
`network = false` conflicts with forwarding.

For parallel services, add this template inside the existing configure
block. Use `host: 18080` instead if a fixed port is required. Fixed host
ports must be distinct and available. Ports are integers from 1 to 65535.

```ruby
config.vm.template :web do |vm|
  vm.forward guest: 8080, host: :auto
end
```

Run `unspin up --template web --name web-a --quiet` with a fresh name.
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
