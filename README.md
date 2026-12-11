# Workstation

Reproducible, Ansible-managed setup for this machine. The first role, `dev-vms`,
provides Qubes-style per-project development VMs on KVM/libvirt so coding
agents (Claude Code etc.) run behind a hardware virtualization boundary instead
of a shared-kernel container.

## Threat model

An agent inside a project VM may run arbitrary hostile code, and may get root
inside that VM. Containment comes from:

- a separate guest kernel (KVM), not Linux namespaces
- **no shared filesystem** — the repo is cloned *inside* the VM; work comes
  back to the host only through git, where you review the diff before merging
- a dedicated SSH keypair (`~/.ssh/dev-vm`) used only toward dev VMs
- **host-enforced network egress**, independent of anything running inside
  the guest — see below

The host-side `git` never executes anything the VM wrote: hooks and config
changes arrive as reviewable diff, not as live files.

### Network egress

Anything enforced only *inside* a VM (its own nftables, iptables, a UID that's
"supposed to" have no network access) can be disabled by root inside that VM —
which is exactly the privilege level a hostile process might reach. So the
real enforcement point is the **host**, which the guest can't see or modify:

- Every VM's network interface carries a libvirt `nwfilter`
  (`vm-egress-lockdown`, defined in `roles/dev-vms/files/network-lockdown/`),
  attached automatically by `vm-new`. It default-denies egress except DNS to
  the gateway, NTP, SSH, and HTTP/HTTPS — and HTTP/HTTPS only to a squid proxy
  on the host (`192.168.122.1:3128`), not directly to the internet. It also
  blocks all traffic between VMs on the same libvirt network (no lateral
  movement from one project VM to another).
- Squid is domain-allowlisted (`roles/dev-vms/files/network-lockdown/allowed_domains.txt`)
  — apt, npm, GitHub/Copilot, VS Code, Anthropic, etc. Add a domain there and
  re-run the playbook (`--tags system`) when new legitimate tooling needs
  reaching. Check `sudo tail -f /var/log/squid/access.log` on the host for
  `TCP_DENIED` entries to find what a VM tried to reach that isn't allowed.
- Inside a VM, `apt` and the shell environment are pre-configured
  (`http_proxy`/`https_proxy` in `/etc/environment`, `/etc/apt/apt.conf.d/95proxy`)
  to use that proxy — this is set up by `vm-new`'s cloud-init, not by the
  nwfilter, so a VM created before this existed needs it added by hand.
- **Opting out per VM**: `vm-new <name> --open-network` attaches the
  `vm-egress-open` nwfilter instead and sets up no proxy. The VM can reach any
  internet host directly, so a hostile process inside it can too: use it for
  VMs whose work the allowlist keeps getting in the way of, not for untrusted
  code. That filter still blocks traffic to other VMs and the host on
  `192.168.122.0/24` (except DNS), since every VM holds its own credentials.
- **Switching an existing VM**: `vm-lockdown <name> off` moves a running VM to
  `vm-egress-open` and removes the proxy settings inside it (`/etc/environment`,
  apt, Docker's systemd drop-in); `vm-lockdown <name> on` does the reverse, and
  `vm-lockdown <name>` shows which it has. The change applies at once and
  survives restarts. Docker inside the VM is restarted to pick up its proxy
  setting, which stops running containers, and programs already running keep
  the proxy settings they started with, so log in again and restart them.
  libvirt does not replace a running VM's rules atomically: for a fraction of
  a second during the switch (0.1-0.3s measured) the VM is not filtered at all,
  other VMs and the host included. The same happens to every running VM using
  a filter when its definition *changes* (re-running the playbook with the
  filters unchanged does not). If that matters for what a VM is running, shut
  it down, change the `filterref` with `virsh edit`, start it, and then run
  `vm-lockdown <name> on|off`: with the filter already in place it only
  updates the proxy settings.
- **This is a backstop, not a substitute for per-project containment.** A
  project running something like a web server as its own dedicated low-priv
  system user (see `example-project`'s `vm-notes/` for a worked
  example: a `wpsrv` user with zero network access at the guest level, since
  the host can't tell WordPress's traffic apart from your own shell's by IP
  alone) still needs that set up inside the VM itself. The host layer catches
  what guest-level containment misses or has disabled; it can't replicate a
  UID-based split it has no visibility into.

### Copied credentials

`vm-new` can copy a Claude Code OAuth token and a GitHub PAT into a new VM
(see [Daily use](#daily-use)) so it comes up already authenticated. Both are
real exceptions to "no shared filesystem" above — deliberately, since the
project the VM exists to run needs *some* credential to reach Claude and
GitHub, and the alternative (typing a login/token into a VM by hand every
time) doesn't change the exposure, just the convenience. Mitigations:

- the GitHub PAT is meant to be a fine-grained token scoped to one repo, not
  your full account — a compromised VM can only affect what that repo's PAT
  permission grants, not every repo you can touch
- the seed ISO carrying both secrets is `chmod 600` right after it's built,
  though libvirt's storage driver may re-chown/re-mode it once attached
  (observed `0644 libvirt-qemu:libvirt-qemu` on this host) — worth verifying
  on a new host rather than assuming it holds
- once copied in, both are as exposed as anything else `vm-dispose` deletes
  with the VM: if a project turns out to need a fully untrusted VM, skip
  `--repo`/rely on no host Claude token and authenticate by hand instead

Recovering a VM that's lost network reachability (e.g. after a live interface
change) sometimes needs `virsh shutdown` + `virsh start` rather than
`virsh reboot` (ACPI reboot isn't reliably handled by these images), or in
the worst case editing the disk offline with `virt-customize`/`virt-copy-out`
(`apt install libguestfs-tools`) while it's shut off. Avoid `virsh reset` —
it's equivalent to pulling power and risks filesystem corruption.

## Fresh install bootstrap

```sh
sudo apt install git ansible
git clone <this-repo> ~/repos/workstation
cd ~/repos/workstation
ansible-playbook site.yml -K
```

Log out and back in once after the first run so the `libvirt` group
membership takes effect.

Tasks are tagged `system` (needs root) and `user`. Without a sudo password
available (e.g. driven by an agent), the system half can run through a
polkit GUI prompt instead:

```sh
pkexec ansible-playbook -i "$PWD/inventory.ini" "$PWD/site.yml" --tags system -e dev_vms_user=$USER
ansible-playbook site.yml --tags user
```

(`pkexec` doesn't reliably preserve the calling shell's working directory, so
`site.yml` and `inventory.ini` are passed as absolute paths here — expanded
by your shell before `pkexec` runs, from wherever you've cloned this repo.)

Re-run the same command(s) any time you pull changes to this repo (e.g. a
new domain in `allowed_domains.txt`, or an updated `vm-new` script) — the
playbook is idempotent, so it only touches what actually changed, and
restarts squid itself if the allowlist did.

If only `allowed_domains.txt` changed, the `squid` tag runs just the squid
tasks instead of the whole playbook:

```sh
ansible-playbook site.yml -K --tags squid
```

## Daily use

```sh
vm-new myproject              # create a VM (options: --mem MB --vcpus N --disk SIZE)
vm-new ai --copy-repos ~/repos  # ...and copy every repo under ~/repos into it
vm-new scratch --open-network # no egress lockdown/proxy (VMs still isolated from each other)
vm-lockdown myproject off     # same for a running VM; "on" puts the lockdown back, no argument shows which
ssh myproject                 # or connect VSCode via Remote-SSH to host "myproject"
vm-keys myproject             # print the VM's own SSH/GPG public keys, to add on GitHub
vm-copy-repos myproject ~/repos  # copy repos into an existing VM (skips ones already there)
vm-list                         # show every dev VM, its state, and its IP if running
vm-ip myproject               # refresh the SSH config entry if the DHCP lease changed
vm-dispose myproject          # destroy the VM and delete its disk
```

`vm-new` boots a copy-on-write overlay of a shared Debian template image, so
creation costs seconds and only the delta in disk. Node.js is installed by
cloud-init on first boot (`VM_NODE_MAJOR` env var overrides the version,
default 22). Claude Code comes from its native installer, run as `dev` so it
lands in `~/.local` and can update itself (an `npm install -g` as root can't).

Project runtimes come from [asdf](https://asdf-vm.com): cloud-init installs it
and the `nodejs` and `php` plugins, then sets the newest Node.js 24 and PHP 8.5
as the `dev` user's defaults in `~/.tool-versions` (override with
`VM_ASDF_NODEJS` / `VM_ASDF_PHP`, which take version prefixes; `VM_ASDF_VERSION`
pins asdf itself). A project's own `.tool-versions` takes precedence. PHP is
compiled from source, so first boot takes several minutes longer; follow it
with `ssh myproject cloud-init status --wait`. VMs created before this need the
same setup done by hand; the steps are the asdf parts of `vm-new`'s cloud-init.

Docker and `docker compose` come from Debian's `docker.io` and
`docker-compose` packages, with `dev` in the `docker` group. The daemon pulls
through the squid proxy (a systemd drop-in, since it doesn't read
`/etc/environment`), and Docker Hub is on the allowlist; images from other
registries (e.g. `ghcr.io`) need their domains added. Containers themselves get
no proxy settings, so a `docker build` step that downloads something needs
`--build-arg http_proxy=...` or a `proxies` entry in `~/.docker/config.json`.

`vm-new` also automates the rest of the setup that used to be manual:

- **VS Code extension**: once the VM has an IP, `vm-new` runs
  `code --remote ssh-remote+<name> --install-extension anthropic.claude-code`
  itself, so the extension is already installed by the time you connect. This
  needs the `code` CLI on your host `PATH` (VS Code: *Shell Command: Install
  'code' command in PATH*, once). If `code` isn't found, or the VM's sshd
  isn't up yet, it just prints a one-line command to run by hand.
- **Claude Code login**: if `~/.config/dev-vms/claude.token` exists on the
  host (or the file `VM_CLAUDE_TOKEN` points to), `vm-new` sets it as
  `CLAUDE_CODE_OAUTH_TOKEN` in the VM's `/etc/environment`, so Claude Code is
  already logged in under your Claude.ai plan — no separate, metered API
  billing, since it's a subscription token rather than an API key. Create it
  once with `claude setup-token` (valid for a year):
  ```sh
  mkdir -p ~/.config/dev-vms && chmod 700 ~/.config/dev-vms
  claude setup-token   # then paste the printed token into:
  echo YOUR_TOKEN > ~/.config/dev-vms/claude.token
  chmod 600 ~/.config/dev-vms/claude.token
  ```
  Don't copy `~/.claude/.credentials.json` instead (as `vm-new` used to): its
  refresh token rotates on use, so the host and the VM log each other out
  with "Login expired". **Tradeoff**: the token now lives inside a VM whose
  whole point is to contain code that might be hostile, so treat it as within
  that VM's blast radius (same as the GitHub PAT below). If the file isn't
  present, `vm-new` says so and you run `claude` inside the VM to log in
  manually. VMs created before this keep the copied session: run `/login` in
  them, or add the `CLAUDE_CODE_OAUTH_TOKEN=` line to `/etc/environment` by hand.
- **Claude Code settings**: the VM's `~/.claude/settings.json` sets
  `cleanupPeriodDays` to 90 (override with `VM_CLAUDE_CLEANUP_DAYS`), so
  transcripts are kept as long as on the host instead of Claude Code's default
  30 days.
- **Composer credentials**: if `$COMPOSER_HOME/auth.json` exists on the host
  (`~/.config/composer/auth.json` when `COMPOSER_HOME` is unset, or the file
  `VM_COMPOSER_AUTH` points to), `vm-new` copies it to
  `~/.config/composer/auth.json` in the VM, so private Composer repositories
  such as Satispress work there. Same tradeoff as the Claude login: those
  credentials are within the VM's blast radius. Typically the file holds:
  - `http-basic` for `satispress.abtion.com`: a Satispress API key as the
    username and the fixed password `satispress`
    (`composer config --global http-basic.satispress.abtion.com <key> satispress`)
  - `github-oauth` for `github.com`, only to lift GitHub's anonymous API rate
    limit. Make it a fine-grained token with *Public repositories (read-only)*
    access and no account permissions, so copying it into every VM exposes
    nothing private (`composer config --global github-oauth.github.com <token>`)

  The VM sets `COMPOSER_HOME` to `~/.config/composer` in `/etc/environment`,
  so it also applies outside login shells (e.g.
  `ssh vm ~/.asdf/shims/composer …`, as the shims are only on `PATH` in login
  and interactive shells). Without it, asdf-php points Composer at
  `~/.asdf/installs/php/<version>/.composer`, which would ignore the copied
  file and lose it on every PHP upgrade. One home shared by all PHP versions is
  Composer's normal layout; only `composer global` packages are tied to a PHP
  version. The same applies on a host that uses asdf's PHP: run
  `composer config --global home` to see where your credentials are, and set
  `COMPOSER_HOME=~/.config/composer` in your shell profile (moving `auth.json`
  there) so they survive upgrades and `vm-new` finds them.
- **Cloning the project**: `vm-new myproject --repo <url>` clones the repo on
  first boot via `gh repo clone`, authenticated with a **fine-grained GitHub
  PAT scoped to just that repo** (not your full GitHub access) — mirroring
  the dedicated-keypair pattern already used for the dev-vm SSH key. Create
  one at github.com → Settings → Developer settings → Fine-grained tokens →
  repository access: only that repo → permission: Contents (read-only, or
  read/write if you want to `git push` from inside the VM), then save it
  where `vm-new` looks by default:
  ```sh
  mkdir -p ~/.config/dev-vms/tokens && chmod 700 ~/.config/dev-vms/tokens
  echo YOUR_TOKEN > ~/.config/dev-vms/tokens/myproject.token
  chmod 600 ~/.config/dev-vms/tokens/myproject.token
  vm-new myproject --repo git@github.com:you/myproject.git
  ```
  (or pass `--github-token-file` to use a different path). Without `--repo`,
  clone manually inside the VM over HTTPS or a read-only deploy key, same as
  before.
- **Git identity and keys**: on first boot every VM generates its own
  ed25519 SSH key and, if your host has `git config --global user.name` and
  `user.email`, a GPG signing key (`Name (vm-name) <email>`, expiring after
  one year), and sets git up to commit as you and sign commits and tags. The
  private keys never exist on the host. Run `vm-keys <name>` to print the
  public halves and add them at GitHub → Settings → SSH and GPG keys; delete
  them there to cut the VM off. They have **no passphrase** on purpose: the AI
  uses them unattended, and an unlocked agent is as usable to it as an
  unencrypted key, so the passphrase wouldn't keep it out. What keeps the VM
  out of production is GitHub-side: protect the branches that deploy
  (required PR review, no force-push), since the key can push anywhere your
  account can. Outbound SSH (port 22) is allowed by the egress filter, so the
  usual `git@github.com:` remotes work.
- **Copying existing repos** (optional): `vm-new <name> --copy-repos ~/repos`,
  or `vm-copy-repos <name> ~/repos` for a VM that already exists, puts every
  git repo up to three levels under that directory at the same relative path
  under `/home/dev/repos`. Copied: all local branches (including unpushed
  ones), tags, remote-tracking refs and remote URLs; the branch or commit
  you have checked out; worktrees; uncommitted changes to tracked files; and
  `.env`/`.env.*` files (treated as dev settings). **Not** copied: any other
  untracked or ignored file (keys, DB dumps, `auth.json`, `node_modules`, ...),
  directories that aren't git repos, and submodule contents (run
  `git submodule update --init` in the VM). Secrets that are *committed* to a
  repo still come along with its history. Repos already in the VM are
  skipped, so re-running it only adds new ones; host git hooks never run.

Push to a branch from inside the VM; fetch and review on the host.

## Claude Code sessions across reboots

A reboot, logout or desktop crash closes every terminal tab and the Claude Code
session in it. `claude-sessions` (installed by the `claude-code` role) brings
them back the way a browser restores its tabs:

- A systemd user timer runs `claude-sessions snapshot` every minute. It records
  each interactive session running in gnome-terminal and which window and tab
  it is in, under `~/.local/state/claude-sessions/`.
- At the next login a notification offers to restore them; **Restore**, or a
  click on the notification itself, opens the same windows with the same tabs, each running `claude --resume <id>` in
  the directory the session was started in. It is offered once per snapshot.
- `claude-sessions restore` does the same from a terminal at any time (it
  lists what it will open and asks first; `--yes` skips the question).
  Sessions that are already open again are skipped, so it is safe to run after
  reopening a few by hand. `claude-sessions list` shows the last 20 snapshots,
  and `claude-sessions restore <name>` restores an older one.

What counts as "before": a snapshot becomes restorable when its
gnome-terminal-server process is gone, which is what a reboot, logout or crash
has in common. A session you close while the terminal keeps running drops out
of the next snapshot and does not come back. Closing the last terminal window
with sessions still in it counts like a crash.

Limits:

- A session is back at its last saved message; one that was working when the
  terminal died has to be told to continue.
- A tab is matched to its session by title, the only thing gnome-terminal
  exposes about a tab (through the accessibility tree: it has no D-Bus call
  for this). A session whose tab is not found, such as a new one that has no
  title yet, is restored as a tab of one extra window.
- Only Claude sessions are restored: plain shell tabs, window positions and
  workspaces are not.
- Up to a minute of changes (a session started or closed) can be missing from
  the last snapshot. The window and tab layout is only read again when the set
  of sessions changes or the stored one is 10 minutes old, because reading it
  stalls gnome-terminal (typing freezes) for up to a second with many windows.
  A tab dragged to another window is therefore picked up within 10 minutes.

## Layout

- `site.yml` — entry point; add future roles (packages, dotfiles, …) here
- `roles/dev-vms/` — virtualization packages, libvirt network, template image
  download, and the `vm-new`/`vm-dispose`/`vm-ip`/`vm-list`/`vm-keys`/
  `vm-copy-repos`/`vm-lockdown` scripts
- `roles/claude-code/` — host Claude Code settings: sets `cleanupPeriodDays`
  (`claude_code_cleanup_period_days`, default 90) in `~/.claude/settings.json`,
  leaving the file's other settings alone
  — and `claude-sessions`, its accessibility helper `claude-sessions-layout`
  and the systemd user units that run them (see above)
- `tests/` — test suite for those scripts (see below)

Paths (template dir, VM pool dir, SSH key) are defined in
`roles/dev-vms/defaults/main.yml`; the scripts in `roles/dev-vms/files/`
default to the same paths (overridable per-invocation via `VM_CONNECT`,
`VM_TEMPLATE`, and `VM_POOL`), so change both together.

## Tests

```sh
tests/run.sh
```

Runs `tests/test_*.sh` against `vm-new`/`vm-dispose`/`vm-ip`/`vm-list`/`vm-copy-repos`/`vm-lockdown` with a stubbed
`virsh`/`qemu-img`/`cloud-localds`/`virt-install`/`ssh-keygen`/`ssh`
(`tests/fixtures/bin/`, put first on `PATH`; the fake `ssh` runs the "remote"
command locally when `STUB_SSH_EXEC=1`, which is how `vm-copy-repos`' git
pushes are tested against a sandbox directory) — no libvirt, KVM, or network
needed, and the real `qemu:///system` connection and `~/.ssh/known_hosts` are
never touched. Each stub logs its argv to `$STUB_LOG` so tests can assert
exactly what a script passed it (e.g. that a domain name goes through
`--domain` rather than positionally, where virsh would parse a flag-like name
as its own option instead of a domain).

`test_claude_sessions.sh` covers `claude-sessions` the same way: processes are
described by files in a fake `/proc` (`CLAUDE_SESSIONS_PROC`), and
`gnome-terminal`, `notify-send` and the layout helper are stubs, so no window
or notification appears.

```sh
tests/run-in-vm.sh
```

Runs the same suite inside a throwaway dev VM instead, for extra assurance
before trusting a change to the stubs themselves — the guest has no real
virsh/qemu-img to fall through to and no `~/.ssh/known_hosts` of its own to
lose. Slower (a couple of minutes, for VM boot) than `tests/run.sh`
(under a second), which stays the one to run while iterating.

```sh
tests/run-integration-in-vm.sh
```

Real, unstubbed integration test: provisions the actual dev-vms role (real
libvirt/KVM, real squid+nwfilter) inside a *nested* throwaway VM
(`vm-new --nested`, needing host CPU/kernel support for nested
virtualization), then runs `tests/run-integration.sh` in it: the real
`vm-new`/`vm-dispose`, booting and disposing an actual inner VM, not stub
argument shapes. The
template image is seeded from the host's own cached copy (with a checksum
computed from that same copy) rather than downloaded again, since the real
download redirects to whichever Debian mirror it picks, which the squid
allowlist can't practically enumerate in advance. Slow (10+ minutes: nested
boot, full package install, an actual inner VM boot) and heavier (two levels
of VM) — for validating real libvirt/virsh behavior before trusting a change
to `vm-new`/`vm-dispose`/`vm-ip` themselves, not for routine iteration.

### CI

GitHub Actions runs `tests/run.sh` on every push to `main` and on pull
requests (`.github/workflows/tests.yml`). A second workflow
(`integration.yml`) runs `tests/run-integration.sh` when the roles, the
playbook or that script change, or when started by hand. A runner is a
throwaway VM with KVM, so `site.yml` is provisioned straight onto it and the
real `vm-new`/`vm-dispose` run there, without the nested outer VM. (With the
outer VM the inner one is three levels deep on a runner, and takes longer to
get an address than `vm-new` waits.)
