# Locked out by the firewall or SSH

## Symptoms
- `ssh -F ssh/config nodeXX` times out, and Ansible reports UNREACHABLE.

## Recovery
1. Use the escape hatch (the Vagrant NAT card): `vagrant ssh nodeXX`
2. Temporarily remove the firewall rules: `sudo nft delete table inet filter`
3. If fail2ban banned you: `sudo fail2ban-client unban --all`
4. If sshd is broken: run `sudo sshd -t` to see the error, fix it in the repo, then run Ansible again.

## After recovery
- Fix the template in the repo, then run `ansible-playbook ansible/site.yml --check --diff --limit nodeXX` before applying it for real.
