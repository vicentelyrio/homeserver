# Testing

- **CI** (every push): yamllint, ansible-lint, `--syntax-check`, gitleaks on
  the full history, and a canary proving gitleaks blocks a planted secret.
- **Integration** (manual, milestone 3): a disposable nested Proxmox VM with
  loop-device mdadm arrays. Documented when storage lands.
