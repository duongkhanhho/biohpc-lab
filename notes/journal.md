# Lab Journal

Running notes on what I learned while building the biohpc-lab cluster.
Newest topics go at the bottom.

---

## Git

### Merging branches with unrelated histories
- Creating a repo on GitHub with "Add a README" makes an `Initial commit` on `main`.
  Running `git init` locally and committing on `master` creates a second, separate root.
  The two branches share no common commit, so `git merge` refuses.
- Fix:
  ```bash
  git switch -c main --track origin/main
  git merge master --allow-unrelated-histories
  git push origin main
  git push origin --delete master   # delete remote branch
  git branch -d master              # delete local branch
  ```
- Prevent it next time:
  - `git config --global init.defaultBranch main`
  - Clone the GitHub repo first, or create it empty (no README).

### `.gitignore` does not untrack files
- `.gitignore` only affects files Git is **not** tracking yet.
- To stop tracking an already-committed file but keep it on disk:
  ```bash
  git rm -r --cached .vscode
  git commit -m "Stop tracking .vscode directory"
  ```
- The file still exists in old commits. If it contained secrets, history would
  need rewriting (and the secret rotated).

---

## Shell

### Brace expansion breaks on spaces
- `mkdir -p roles/common/{tasks, handlers}` creates garbage directories like
  `{tasks,` and `handlers}` because the shell splits on spaces first.
- Correct: `mkdir -p roles/common/{tasks,handlers,templates,defaults}`
- Preview with `echo` before running: `echo roles/common/{tasks,handlers}`
- `rmdir` is a safe way to undo: it only removes **empty** directories.

### zsh does not word-split variables
- `S="ssh -F ssh/config"; $S node01` fails in zsh (it looks for a command
  literally named `ssh -F ssh/config`). Use a function instead:
  `S() { ssh -F ssh/config "$@"; }`

---

## SSH

### Two ways to reach the VMs
| | `ssh_config` (generated) | `ssh/config` (hand-written) |
|---|---|---|
| Created by | `make up` → `vagrant ssh-config > ssh_config` | me |
| Connects to | `127.0.0.1` via NAT-forwarded ports (2247–2250) | management IPs `10.10.0.x` via vmnet2 |
| Key | Vagrant's per-VM private key | `~/.ssh/biohpc_ed25519` |
| Stability | Ports can change after each `vagrant up` | Fixed IPs, write once |

- `-F <file>` makes SSH read **only** that file and ignore `~/.ssh/config`,
  so the two never conflict.
- Paths in `-F` and relative `UserKnownHostsFile` are resolved from the
  **current directory** → always run from the project root.
- Alternative to typing `-F` every time: add
  `Include ~/infra-projects/biohpc-lab/ssh/config` at the **top** of
  `~/.ssh/config` (before any `Host` block), after making paths absolute.

### Installing my own key into the VMs
- Added a `file` + `shell` provisioner in the `Vagrantfile` that appends
  `~/.ssh/biohpc_ed25519.pub` to `/home/vagrant/.ssh/authorized_keys`.
- Provisioners only run on first `vagrant up` or on `vagrant provision`;
  already-running VMs need `vagrant provision`.
- Debug auth with `ssh -v`: look for `Offering public key` →
  `Server accepts key` → `Authenticated ... using "publickey"`.

### Interactive session vs. remote command
- `ssh host` → opens an interactive shell **with** a TTY; stays until `exit`.
- `ssh host <command>` → runs the command, streams output back, returns its
  exit code, then disconnects. **No** TTY.
- The local shell processes the line first:
  ```bash
  ssh -F ssh/config node01 echo $HOME     # /Users/admin   (expanded on the Mac)
  ssh -F ssh/config node01 'echo $HOME'   # /home/vagrant  (expanded on node01)
  ssh -F ssh/config node01 hostname; hostname   # 2nd hostname runs locally
  ssh -F ssh/config node01 'dmesg | grep -i error'   # whole pipe runs remotely
  ```
- Force a TTY for interactive programs: `ssh -t -F ssh/config node01 htop`

### TTY
- Originally "teletypewriter"; today a pseudo-terminal (`/dev/pts/N`, `/dev/ttysNNN`).
- Provides: Ctrl+C/Ctrl+Z signals, line editing, hidden password input,
  window size, cursor control/colors.
- Programs check whether they have a TTY and change behavior
  (`ls` colors, `sudo` password prompt, `htop`/`vim` need one).
- Ansible runs without a TTY → everything must be non-interactive
  (e.g. passwordless sudo).

### Bastion / jump host
- One host is the only SSH entry point; internal hosts are reached through it.
  In this lab `login01` is the bastion:
  ```
  Host node0*
    ProxyJump login01
  ```
- `ProxyJump` (`-J`) tunnels a TCP connection through the bastion and does the
  SSH handshake end-to-end from my Mac. The private key never leaves the Mac,
  and the bastion cannot read the session.
- Avoid the old `ssh -A` (agent forwarding) pattern: root on the bastion could
  use my agent.
- In this lab the bastion is only a convention: the Mac has `10.10.0.1` on the
  mgmt network and can reach nodes directly. Enforcing it needs a firewall.

---

## Firewall (ufw)

- `ufw` = Uncomplicated Firewall, Ubuntu's front end for iptables/nftables
  (netfilter in the kernel). Installed but **inactive** by default.
- Rules are evaluated in order; **first match wins**.
- Avoid locking yourself out over SSH: allow SSH **before** setting
  default-deny and enabling.
  ```bash
  sudo ufw allow from 10.10.0.0/24 to any port 22 proto tcp
  sudo ufw default deny incoming
  sudo ufw enable
  ```
- Ports this cluster will need if a firewall is enabled:
  SSH 22/tcp, chrony 123/udp, Ceph MON 3300 + 6789/tcp,
  Ceph OSD/MGR 6800–7300/tcp, Slurm 6817–6818/tcp.
- In Ansible use `community.general.ufw`, not `command: ufw ...`.

---

## Ansible

### `ansible.cfg`
```ini
[defaults]
inventory = ansible/inventory/hosts.ini
roles_path = ansible/roles        # note: roles_path, not role_path
interpreter_python = auto_silent

[ssh_connection]
ssh_args = -F ssh/config -o ControlMaster=auto -o ControlPersist=60s
pipelining = True
```
- Ansible only picks up `ansible.cfg` from the current directory → run from project root.
- `ssh_args` **replaces** the defaults, so ControlMaster/ControlPersist must be repeated.
- `ControlPersist` reuses SSH connections; `pipelining` avoids copying temp files.
- A misspelled key (e.g. `role_path`) is silently ignored.

### Ad-hoc commands
- `ansible all -a "chronyc sources"` → runs on every host with the default
  `command` module.
- `command` does not use a shell (no `|`, `>`, `$VAR`); use `-m shell` for that.
- `command` always reports `CHANGED`; check `rc=0` instead.
  In playbooks use `changed_when: false` for read-only commands.
- `-b` (become) runs with sudo.

### YAML / task syntax
- A tasks file is a YAML list; each `- name:` is one task.
- Indentation (spaces only) defines structure.
  `loop`, `notify`, `when` sit at the same level as the module name, not inside it.
- Use FQCN module names: `ansible.builtin.apt`, `ansible.posix.authorized_key`.
  `ansible.posix` is not included in `ansible-core`.
- Quote values that **start** with `{{` (otherwise YAML sees a dict).
- Quote file modes: `mode: "0644"` (unquoted `0644` may be parsed as a number).
- Modules describe desired **state** → idempotent; re-running is safe.

### Patterns from the `common` role
- `apt` with a list in `name:` installs everything in one transaction;
  `cache_valid_time: 3600` avoids `apt update` on every run.
- `notify` + handler: handler runs once at the end of the play, only if
  something changed. A separate `service: state=started enabled=true` task is
  still needed to guarantee the service is running.
- `user` with `groups: sudo` needs `append: true`, otherwise other groups are removed.
- Order matters: create the user before `authorized_key`.
- Sudoers drop-in: `/etc/sudoers.d/90-<user>`, `mode: "0440"`,
  `validate: "visudo -cf %s"` (a broken sudoers file breaks sudo entirely),
  content must end with `\n`.
- `lookup('file', ...)` runs on the control node (my Mac), not the target.

### Variables
- Role `defaults/` = lowest precedence → easy to override from
  `group_vars/`, `host_vars/`, or `-e`. Put tunable values there.
- Role `vars/` has high precedence; `group_vars` cannot override it.
- Prefix role variables with the role/service name (`chrony_allow_network`).
- A name mismatch (`admin_user` vs `admin_users`) → "is undefined" error.

### Jinja2 templates
| Tag | Purpose |
|---|---|
| `{{ ... }}` | print a value |
| `{% ... %}` | control flow (`if`, `for`); must close with `endif`/`endfor` |
| `{# ... #}` | Jinja comment, removed from output |
| `# ...` | plain text (comment in the rendered config) |

- Templates render on the control node; each host gets its own output.
- Useful variables: `inventory_hostname`, `groups['login']`, `hostvars[h].mgmt_ip`.
- `hostvars[groups['login'][0]].mgmt_ip` → first host in group `login` → its mgmt IP.
- Ansible enables `trim_blocks` (newline after `{% %}` removed) but not
  `lstrip_blocks` → don't indent `{% %}` tags, or add `#jinja2: lstrip_blocks: True`.

---

## Networking in this lab

| Network | Subnet | VM interface | Mac interface | Inventory var | Used for |
|---|---|---|---|---|---|
| mgmt (vmnet2) | `10.10.0.0/24` | `mgmt0` | `bridge104` = `10.10.0.1` | `mgmt_ip` | SSH, Ansible, chrony, Slurm |
| storage (vmnet3) | `10.20.0.0/24` | `stor0` | `bridge103` = `10.20.0.1` | `storage_ip` | Ceph |

- `storage_ip` is each host's **own** address on the storage network, not the
  address of a storage server.
- `/etc/hosts` is rendered from inventory: `node02` → mgmt IP,
  `node02-stor` → storage IP. Pick the network by name.
- `getent hosts <name>` resolves the way the system does (`/etc/hosts` + DNS
  per `nsswitch.conf`). `dig`/`nslookup` query DNS only and ignore `/etc/hosts`.
- `ping -c 2 <host>`: stop after 2 packets. Without `-c`, ping runs forever
  and an Ansible/SSH command never returns. `-W 1` = 1 s timeout per packet.

---

## Time sync (chrony)

### Design
- Ceph cares that nodes agree **with each other** (MON warns above 0.05 s skew),
  not about absolute accuracy.
- `login01` syncs from `ntp.ubuntu.com` and serves time to the mgmt network;
  nodes sync only from `login01`.
- Replacing Ubuntu's default `chrony.conf` also drops
  `sourcedir /etc/chrony/sources.d`, so nodes don't silently add Ubuntu's NTS
  pools.

### Directives
| Directive | Meaning |
|---|---|
| `pool ... iburst maxsources 4` | use up to 4 servers; `iburst` = fast initial sync |
| `allow 10.10.0.0/24` | let this subnet query us (otherwise client-only) |
| `local stratum 10` | keep serving local time if upstream is lost |
| `server <ip> iburst` | sync from a specific server |
| `driftfile` | remember clock drift across reboots |
| `makestep 1.0 -1` | step if off by > 1 s, any time (good for suspended VMs) |
| `rtcsync` | copy system time to the hardware clock |

### Reading `chronyc sources`
```
MS Name/IP address    Stratum Poll Reach LastRx Last sample
^* login01                 10    6    17     57  -4877ns[-51us] +/- 356us
```
- `^` = server, `*` = currently selected source
  (`+` combined, `-` excluded, `?` unreachable, `x` falseticker).
- Stratum = distance from a reference clock.
- Poll = log2 seconds (6 → 64 s).
- Reach = octal bitmask of the last 8 polls (`17` = last 4 OK, `377` = all 8 OK).
- Last sample = adjusted offset `[measured offset]` +/- error bound.
- Nodes showed `login01` at **stratum 10** right after restart: login01 hadn't
  synced upstream yet and was serving local time. After a few minutes it should
  show stratum 3.
- Other checks: `chronyc tracking` (`Leap status: Normal`),
  `chronyc clients` (needs sudo), `chronyc sourcestats`.

---

## Ceph planning

- `node01`–`node03`: MON + MGR + OSD (2 × 25 GB disks each). `login01`: client.
- Clients only need the MON list; they then talk **directly** to every OSD →
  no single storage endpoint, no VIP needed (unless RGW/NFS later).
- `public_network = 10.20.0.0/24`. A separate `cluster_network` is optional
  and not worth it for a 3-node lab.
- With cephadm, add hosts by storage IP: `ceph orch host add node02 10.20.0.12`.
