SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help doctor scan

help: ## Diese Übersicht
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*## "}{printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

doctor: ## Lokale Voraussetzungen prüfen
	@bash scripts/doctor.sh

scan: ## Sicherheits-Scans wie in CI (Secrets, Abhängigkeiten, Fehlkonfigurationen, Workflows)
	gitleaks git --config .gitleaks.toml --redact .
	trivy fs --scanners vuln,secret,misconfig --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 .
	zizmor --offline .
