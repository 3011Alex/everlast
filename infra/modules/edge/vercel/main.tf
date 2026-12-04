# Next.js-App auf Vercel. Deployments kommen aus CI (vercel deploy --prod --skip-domain → Gate → vercel promote,
# ADR 0004), nicht aus einer Git-Verknüpfung – so bleibt das Release-Gate vor jedem Produktiv-Traffic.
resource "vercel_project" "app" {
  name           = "everlast-${var.umgebung}"
  team_id        = var.team_id
  framework      = "nextjs"
  root_directory = "apps/web"
  resource_config = {
    function_default_regions = ["fra1"] # neben Supabase eu-central-1
  }
  # Alte Clients bekommen nach einem Deployment noch ihre Assets (kein ChunkLoadError beim Umschalten)
  skew_protection = "12 hours"
  # Preview-Deployments nur für Team-Mitglieder; Produktion öffentlich
  vercel_authentication = {
    deployment_type = "standard_protection"
  }
}

# Das Gate (Smoke-Test) erreicht das noch nicht beförderte Deployment nur über seine geschützte *.vercel.app-URL:
# mit dem Header x-vercel-protection-bypass. Vercel erzeugt das Secret; es steht im State und kommt als CI-Secret ins
# Gate. Rotation: tofu apply -replace auf diese Ressource (Runbook secrets.md).
resource "vercel_project_protection_bypass" "gate" {
  project_id = vercel_project.app.id
  team_id    = var.team_id
  note       = "Release-Gate (CI)"
}

resource "vercel_project_domain" "app" {
  project_id = vercel_project.app.id
  team_id    = var.team_id
  domain     = var.hostname
}

# Laufzeit-Konfiguration wie lokal (ADR 0005). Supabase-URL und Publishable Key sind öffentlich (RLS schützt die
# Daten); der Publishable Key existiert erst nach dem ersten Apply des Supabase-Projekts (Runbook erster-apply).
locals {
  variablen = merge(
    {
      SUPABASE_URL       = var.supabase_url
      LLM_BASE_URL       = var.llm_base_url
      EMBED_BASE_URL     = var.llm_base_url # wie lokal: Embedding und Chat am selben Endpunkt
      CHAT_MODEL         = var.chat_model
      EMBED_MODEL        = var.embed_model
      SENTRY_ENVIRONMENT = var.umgebung
    },
    var.supabase_publishable_key == null ? {} : { SUPABASE_PUBLISHABLE_KEY = var.supabase_publishable_key },
  )
}

resource "vercel_project_environment_variables" "app" {
  project_id = vercel_project.app.id
  team_id    = var.team_id
  variables = concat(
    # Pflichtfeld seit Provider 4.8: Diese Werte sind öffentlich (URL, Modellnamen, Publishable Key) und bleiben lesbar
    [for k, v in local.variablen : { key = k, value = v, target = ["production", "preview"], sensitive = false }],
    # Die DSN erlaubt nur das Senden von Ereignissen, wird aber trotzdem nicht im Dashboard angezeigt
    var.sentry_dsn == null ? [] : [{ key = "SENTRY_DSN", value = var.sentry_dsn, target = ["production"], sensitive = true }],
  )
}

# Rate-Limit vor dem teuren Pfad: Jede Chat-Frage kostet Embedding + LLM-Inferenz
resource "vercel_firewall_config" "app" {
  project_id = vercel_project.app.id
  team_id    = var.team_id
  enabled    = true

  rules {
    rule {
      name        = "chat-rate-limit"
      description = "Höchstens ${var.chat_limit_pro_minute} Chat-Anfragen pro Minute und IP"
      condition_group = [{
        conditions = [{ type = "path", op = "eq", value = "/api/chat" }]
      }]
      action = {
        action = "rate_limit"
        rate_limit = {
          algo   = "fixed_window"
          window = 60
          limit  = var.chat_limit_pro_minute
          keys   = ["ip"]
          action = "deny"
        }
      }
    }
  }
}
