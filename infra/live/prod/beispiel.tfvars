# Beispielwerte für den Plan ohne Konto (scripts/cloud-plan.sh prod). Echte Werte: prod.auto.tfvars (gitignored).
konto_id                 = "333333333333"
hostname                 = "notebook.example.com"
zone_name                = "example.com"
cloudflare_zone_id       = "023e105f4ecef8ad9ca31a8372d0c353"
supabase_organization_id = "beispiel-org"
llm_base_url             = "https://inferenz.example.com"
chat_model               = "gemma4:31b"
worker_image             = "ghcr.io/3011alex/everlast-worker@sha256:0000000000000000000000000000000000000000000000000000000000000000"
flow_logs                = false # bräuchte einen API-Aufruf (aws_caller_identity)
