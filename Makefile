SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

# Dienste der lokalen Supabase, die das Projekt nicht braucht (weniger Ressourcen, weniger Angriffsfläche)
SUPABASE_EXCLUDE := realtime,imgproxy,logflare,vector,supavisor
# Herkunft der Images für release/up/e2e: lokal bauen oder die von release.yml signierten aus GHCR (Gate Signatur)
export QUELLE ?= lokal

.PHONY: help doctor scan db-up db-down db-reset test-db test-ingest lint-migrations up down fake-llm release rollback smoke e2e live-test

help: ## Diese Übersicht
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*## "}{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

doctor: ## Lokale Voraussetzungen prüfen
	@bash scripts/doctor.sh

scan: ## Sicherheits-Scans wie in CI (Secrets, Abhängigkeiten, Fehlkonfigurationen, Workflows)
	gitleaks git --config .gitleaks.toml --redact .
	trivy fs --scanners vuln,secret,misconfig --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 .
	zizmor --offline .

db-up: ## Lokale Supabase starten (wendet alle Migrationen an)
	pnpm exec supabase start -x $(SUPABASE_EXCLUDE)
# Die CLI legt die Edge Runtime als einzigen Dienst ohne Restart-Policy an: Nach einem Docker-Neustart fehlt sie
# sonst, und „supabase start“ meldet trotzdem „already running“. Policy nachziehen und den Container starten.
	docker update --restart unless-stopped supabase_edge_runtime_everlast >/dev/null
	docker start supabase_edge_runtime_everlast >/dev/null

db-down: ## Lokale Supabase stoppen
	pnpm exec supabase stop

db-reset: ## Datenbank verwerfen und aus den Migrationen neu aufbauen
	pnpm exec supabase db reset

test-db: ## DB-Invarianten (pgTAP), RLS mit echten Tokens, Migrations-Parität inkl. Selbsttest
	pnpm exec supabase test db
	eval "$$(bash scripts/supabase-env.sh)" && pnpm --filter @everlast/rls-tests test
	bash scripts/db-parity.sh
	bash scripts/db-parity.sh --selbsttest

test-ingest: ## Ingest: Edge Function (Deno + echte Tokens) und Worker gegen DB/Storage mit Fake-LLM
	bash scripts/test-ingest.sh

lint-migrations: ## Migrationen auf gefährliche Muster prüfen (Sperren, Datenverlust)
	pnpm exec squawk supabase/migrations/*.sql

up: ## Lokalen Stack starten (letzter Release-Stand; beim ersten Mal: Release von HEAD) → http://notebook.localhost:8080
	@if jq -e .active_color infra/live/local/release.auto.tfvars.json >/dev/null 2>&1; then bash scripts/worker-passwort.sh && bash scripts/tofu.sh apply -input=false -auto-approve && bash scripts/llm-bereit.sh; 	else bash scripts/release.sh; fi

fake-llm: ## Test-Double statt Ollama starten und den Stack darauf umstellen (danach make up)
	bash scripts/fake-llm.sh

down: ## Lokalen Stack samt Release-Stand entfernen (Supabase läuft weiter: make db-down)
	bash scripts/tofu.sh destroy -input=false -auto-approve
	rm -f infra/live/local/release.auto.tfvars.json

release: ## Blue/Green-Release von HEAD (Gates: Health, Smoke; danach Umschalten). QUELLE=ghcr: signierte Images
	bash scripts/release.sh

rollback: ## Zurück auf die vorherige Farbe
	bash scripts/rollback.sh

smoke: ## Smoke-Test gegen http://notebook.localhost
	bash scripts/smoke.sh http://notebook.localhost

e2e: ## Release-Prozess Ende-zu-Ende nachweisen (setzt den Stack neu auf)
	bash scripts/e2e.sh

live-test: ## Live-Aufbau (deploy/docker-compose.truenas.yml) mit Test-Schlüsseln und Fake-LLM nachbauen und prüfen
	bash scripts/live-test.sh
