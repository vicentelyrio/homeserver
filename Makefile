VENV ?= .venv
BIN  := $(abspath $(VENV))/bin
INV  ?= inventories/example

.PHONY: setup lint syntax canary leaks installer-test backup-test lxc-test app-test drift-test secrets-test role-test drift check

setup: ## Create venv, install Python deps, collections and git hooks
	python3 -m venv $(VENV)
	$(BIN)/pip install -q -r requirements-dev.txt
	$(BIN)/ansible-galaxy collection install -r requirements.yml
	tests/install-gitleaks.sh $(BIN)
	$(BIN)/pre-commit install

lint: ## yamllint + ansible-lint
	$(BIN)/yamllint --strict .
	$(BIN)/ansible-lint

syntax: ## Syntax-check every playbook
	$(BIN)/ansible-playbook -i $(INV) --syntax-check playbooks/site.yml playbooks/installer.yml playbooks/discover.yml playbooks/restore.yml

installer-test: ## Installer renders and refuses loose disk filters
	PATH="$(BIN):$$PATH" tests/installer-guard.sh

backup-test: ## Backup templates render; safety checks refuse bad settings
	PATH="$(BIN):$$PATH" tests/backup-guard.sh
	RENDER_DIR=$$(mktemp -d) $(BIN)/ansible-playbook -i $(INV) tests/render-backup.yml

lxc-test: ## pct config diff logic (unit) + example containers render
	$(BIN)/python -m unittest discover -s tests -p 'test_*.py'
	$(BIN)/ansible-playbook -i $(INV) tests/render-lxc.yml

app-test: ## Render every catalog app; check pins, .env quoting, hooks (+ compose config if Docker)
	D=$$(mktemp -d) && RENDER_DIR=$$D $(BIN)/ansible-playbook -i $(INV) tests/render-apps.yml && $(BIN)/python tests/sqlite-hooks.py $$D && tests/compose-config.sh $$D

drift-test: ## Drift report parser classifies clean / drift / failed runs
	tests/drift-check-test.sh

secrets-test: ## Playbooks see decrypted SOPS values (skipped without sops/age)
	PATH="$(BIN):$$PATH" tests/sops-vars.sh

role-test: ## sshd reload, fresh-host preview, no secrets with -v, container connection
	PATH="$(BIN):$$PATH" tests/role-guards.sh

drift: ## Drift check against a real server: make drift INV=../homeserver-private/inventory
	scripts/drift-check.sh $(INV)

canary: ## Prove gitleaks catches a planted secret
	PATH="$(BIN):$$PATH" tests/gitleaks-canary.sh

leaks: ## Scan the working tree for secrets
	$(BIN)/gitleaks dir --no-banner --config .gitleaks.toml --redact .

check: lint syntax installer-test backup-test lxc-test app-test drift-test secrets-test role-test leaks canary
