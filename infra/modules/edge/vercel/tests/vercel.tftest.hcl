mock_provider "vercel" {}

variables {
  umgebung     = "dev"
  hostname     = "dev.notebook.example.com"
  supabase_url = "https://abcdefghijklmnopqrst.supabase.co"
  llm_base_url = "https://inferenz.example.com"
  chat_model   = "gemma4:31b"
}

run "projekt" {
  command = plan

  assert {
    condition     = vercel_project.app.resource_config.function_default_regions == toset(["fra1"])
    error_message = "Funktionen in Frankfurt (neben der Datenbank, EU)"
  }

  assert {
    condition     = vercel_project.app.vercel_authentication.deployment_type == "standard_protection"
    error_message = "Previews nicht öffentlich"
  }

  assert {
    condition = anytrue([for r in vercel_firewall_config.app.rules.rule :
    r.action.action == "rate_limit" && r.condition_group[0].conditions[0].value == "/api/chat"])
    error_message = "Rate-Limit auf /api/chat"
  }

  # Alles, was die App liest (process.env in apps/web), ist gesetzt
  assert {
    condition = length(setsubtract(["SUPABASE_URL", "LLM_BASE_URL", "EMBED_BASE_URL", "CHAT_MODEL", "EMBED_MODEL"],
    [for v in vercel_project_environment_variables.app.variables : v.key])) == 0
    error_message = "Variablen der App vollständig"
  }

  # Ohne Publishable Key und DSN keine leeren Variablen
  assert {
    condition     = !anytrue([for v in vercel_project_environment_variables.app.variables : contains(["SUPABASE_PUBLISHABLE_KEY", "SENTRY_DSN"], v.key)])
    error_message = "Optionale Variablen nur, wenn gesetzt"
  }
}

# Apply gegen den Mock: erst dann sind die IDs bekannt
run "gate_bypass" {
  command = apply

  assert {
    condition     = vercel_project_protection_bypass.gate.project_id == vercel_project.app.id
    error_message = "Gate erreicht das geschützte Deployment dieses Projekts"
  }
}

run "mit_dsn" {
  command = plan

  variables {
    sentry_dsn = "https://schluessel@o0.ingest.de.sentry.io/0"
  }

  assert {
    condition     = anytrue([for v in vercel_project_environment_variables.app.variables : v.key == "SENTRY_DSN" && v.sensitive == true])
    error_message = "DSN als sensitive Variable"
  }
}
