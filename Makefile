export VAGRANT_DEFAULT_PROVIDER=vmware_desktop

.PHONY: up destroy status suspend resume halt provision ping check ssh-config

up:
	vagrant up
	vagrant ssh-config > ssh_config

destroy:
	vagrant destroy -f
	rm -rf .disks ssh/known_hosts
	
status:
	vagrant status

suspend:
	vagrant suspend

resume:
	vagrant resume

halt:
	vagrant halt

provision:
	ansible-playbook ansible/site.yml

ping:
	ansible all -m ping

check:
	ansible-playbook ansible/site.yml --check --diff