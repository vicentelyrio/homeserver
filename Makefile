VENV ?= .venv
BIN  := $(abspath $(VENV))/bin
INV  ?= inventories/example

.PHONY: setup lint syntax canary leaks installer-test check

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
	$(BIN)/ansible-playbook -i $(INV) --syntax-check playbooks/site.yml playbooks/installer.yml

installer-test: ## Installer renders and refuses loose disk filters
	PATH="$(BIN):$$PATH" tests/installer-guard.sh

canary: ## Prove gitleaks catches a planted secret
	PATH="$(BIN):$$PATH" tests/gitleaks-canary.sh

leaks: ## Scan the working tree for secrets
	$(BIN)/gitleaks dir --no-banner --config .gitleaks.toml --redact .

check: lint syntax installer-test leaks canary
