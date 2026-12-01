# ADR 0002: Host firewall with nftables, default deny, and a Vagrant escape hatch

- **Status:** Accepted
- **Date:** 2026-12-02
- **Scope:** `ansible/roles/firewall` (all hosts: `login01`, `node01`-`node03`)

## Context

The lab is a four-VM cluster on Ubuntu 24.04 (VMware Fusion, managed by Vagrant and Ansible):

| Host | Role |
|---|---|
| `login01` | Login node and SSH bastion |
| `node01`-`node03` | Compute / storage nodes (Slurm and Ceph later) |

Each VM has three network cards:

| Card | Network | Used for |
|---|---|---|
| `eth0` | Vagrant NAT (DHCP) | `vagrant ssh`, internet access |
| `mgmt0` | `10.10.0.0/24` | SSH, Ansible, NTP, Slurm |
| `stor0` | `10.20.0.0/24` | Ceph |

We want a host firewall that enforces the bastion model (nodes are reached only through
`login01`), isolates the storage network, and is managed entirely from the repository.

## Decision

Use **nftables**, deployed by Ansible as one ruleset file (`/etc/nftables.conf`) per host,
with a **default-deny** input policy, a deliberate **escape hatch on `eth0`**, and a
**"create then delete" table reset** instead of `flush ruleset`.

The sections below answer the four questions behind that decision.

---

### 1. Why nftables instead of ufw or iptables

| | ufw | iptables | nftables (chosen) |
|---|---|---|---|
| What it is | Front end that generates iptables rules | Legacy tool; on Ubuntu 24.04 it is already a compatibility layer (`iptables-nft`) on top of nf_tables | The native kernel packet-filtering framework |
| IPv4 + IPv6 | Handled, but through two rule sets underneath | Separate tools (`iptables`, `ip6tables`) | One `inet` table covers both |
| Sets and per-interface rules | Awkward or unavailable | Needs `ipset` for sets | Native: `set cluster_storage`, `iifname "stor0"` |
| Applying changes | Rule by rule | Rule by rule, or `iptables-restore` per table | `nft -f` loads the whole file as **one atomic transaction** |
| Syntax check before applying | None | Limited | `nft -c -f file` (used as `validate:` in the Ansible `template` task) |
| Fits Ansible templating | Poorly (imperative commands) | Poorly | Well: the ruleset is a single declarative file |

Reasons, in order of importance:

1. **The ruleset is data-driven.** The `cluster_storage` set is generated from the inventory
   (`groups['all'] | map('extract', hostvars, 'storage_ip')`), and the bastion and node variants differ
   by a Jinja `if`. A single declarative file expresses this directly.
2. **Safe deployment.** `validate: "nft -c -f %s"` rejects a broken file before it reaches `/etc/nftables.conf`,
   and `nft -f` applies it atomically. A typo cannot leave a host half-configured.
3. **Persistence is built in.** The `nftables` service loads `/etc/nftables.conf` at boot. No extra
   persistence package is needed.
4. **Ecosystem fit.** fail2ban 1.0.2 (the Ubuntu 24.04 package) ships native `nftables-multiport` and
   `nftables-allports` actions, so bans and our ruleset use the same backend.
5. **One tool manages the firewall.** The role removes `ufw` so two tools never fight over the rules.

Trade-offs accepted: nftables syntax is less widely known than iptables or ufw, and most Ceph and Slurm
firewall documentation is written for firewalld or iptables, so ports must be translated by hand.

---

### 2. Why default deny (whitelist)

The `input` chain uses `policy drop`. Only the following is accepted:

- loopback, established/related connections, ICMP and ICMPv6;
- `eth0`: SSH and DHCP replies (see section 3);
- `mgmt0` on `login01`: SSH and NTP from `mgmt_cidr`;
- `mgmt0` on nodes: SSH **only from the bastion**;
- `stor0`: anything, but only from addresses in `cluster_storage`.

`forward` is `drop` (these VMs are not routers). `output` is `accept`.

Reasons:

- **A forgotten service stays closed, not open.** With a blacklist, every new daemon is exposed until
  someone notices. With a whitelist, every inbound dependency has to be named in the repository and
  reviewed.
- **It enforces the bastion model.** Nodes accept SSH only from `bastion_ip`, so reaching a node
  directly from the Mac fails by design instead of by convention.
- **It makes missing rules visible.** The last rule logs dropped packets (`nft-drop:`, at most 5 per
  minute) before the policy drops them: `journalctl -k | grep nft-drop`.
- **The storage network is isolated.** Only cluster members can talk to Ceph daemons.

Consequences:

- Every new service needs an explicit rule. Today these are **blocked on purpose** and must be added when
  the services are installed: Slurm (6817/6818), the Ceph dashboard (8443) on `mgmt0`.
- `output` is not filtered. This is a conscious simplification for a lab (apt and upstream NTP just work).
  Egress filtering is out of scope.
- **Rollout order matters.** Enabling a stateful firewall on `login01` while Ansible connections are
  forwarded through it can stall them: connections opened before the ruleset existed are picked up
  mid-stream, and their replies are not matched by `established`. We hit this once (a playbook hung on
  `node02`). So `site.yml` applies the role to `compute` first and to `login` last, and the bastion also
  accepts replies with source port 22 (`tcp sport 22`) from `mgmt_cidr`.

---

### 3. Why keep an SSH escape hatch on `eth0`, and its risk

The ruleset always allows, on `eth0`:

```
iifname "eth0" tcp dport 22 accept
iifname "eth0" udp sport 67 udp dport 68 accept
```

Why:

- `vagrant ssh` reaches a VM through a port forward on the Mac (`127.0.0.1:2247-2250`) and the VMware NAT
  network, arriving on `eth0`. This path is **independent of the `mgmt0` and `stor0` rules**, so a wrong
  ruleset can always be repaired without console access. The recovery steps are in
  `docs/runbooks/firewall-lockout.md`.
- The DHCP rule is needed because `eth0` gets its address by DHCP, and DHCP replies are not
  "established" traffic. Without it the lease expires, `eth0` loses its IP, and the hatch closes.
- It keeps working under the SSH hardening: `vagrant` stays in `AllowUsers`.

Risk (accepted for this lab):

- **Anyone who can act as the logged-in user on the Mac can get a root shell on every VM.** The
  `vagrant` user has passwordless sudo, and its private keys sit in `.vagrant/machines/*/vmware_desktop/private_key`
  (mode `0600`). `vagrant ssh` therefore bypasses the bastion, the `mgmt0` rules, and fail2ban.
  Malware running as that user gets the same access.
- **Not yet verified:** which host addresses the VMware NAT port forwards listen on. If they listen
  on all interfaces instead of only `localhost`, machines on the same LAN could also reach the hatch.
  Check with `sudo lsof -nP -iTCP -sTCP:LISTEN | grep -E ':(224[7-9]|2250) '`.

Mitigations in place or required:

- `.vagrant/` is in `.gitignore`. It must never be committed.
- The threat model assumes the Mac is a single-user development machine that we trust.
- In any real deployment this hatch must be replaced by out-of-band access (BMC/IPMI or serial console)
  and the two `eth0` rules removed.

Possible follow-ups (not implemented): make the `eth0` rules conditional on a variable such as
`firewall_escape_hatch`, and restrict them to the NAT gateway address.

---

### 4. Why "create then delete table" instead of `flush ruleset`

The template starts with:

```
table inet filter
delete table inet filter

table inet filter { ... }
```

Reasons:

- **It is idempotent.** `table inet filter` creates the table if it does not exist (and does nothing if it
  does), so `delete table inet filter` never fails with "No such file or directory" on the first run.
- **It replaces only our table.** `flush ruleset` removes every table of every family, including the
  table fail2ban creates for its bans, and any tables created by container runtimes. That would silently
  drop active bans and container networking rules on every reload. Ubuntu's stock `/etc/nftables.conf`
  begins with `flush ruleset`; our role replaces that file.
- **It is still atomic.** `nft -f` processes the whole file as a single transaction, so there is no
  moment without a firewall, and if the file has an error nothing is applied and the old rules stay.
  Established connections survive a reload because connection tracking is separate from the tables.

Trade-off: only the `inet filter` table is managed. Stale rules in any other table are not cleaned up,
and nobody else may define a table with that name.

---

## Consequences summary

**Positive**

- The whole firewall is one reviewed, validated, atomically applied file per host.
- The bastion model and storage isolation are enforced, not just conventions.
- Dropped packets are logged, which makes missing rules easy to find.
- fail2ban and our ruleset coexist without overwriting each other.

**Negative / to watch**

- The `eth0` escape hatch weakens isolation (section 3) and must be removed outside a lab.
- New services must add their own rules, and the compute-first rollout order must be kept.
- `output` is unrestricted.

## Related

- `ansible/roles/firewall/templates/nftables.conf.j2`
- `ansible/roles/firewall/tasks/main.yml`
- `docs/runbooks/firewall-lockout.md`
