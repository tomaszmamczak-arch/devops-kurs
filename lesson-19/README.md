# Ansible Lesson 19

## Vault access & rotation
- **New user:** share password file out-of-band, save to `~/.ansible/vault-<env>.txt` with `chmod 600`.
- **Rotate password:** `ansible-vault rekey --vault-id prod@~/.ansible/vault-prod.txt environments/prod/group_vars/all/vault.yml`
