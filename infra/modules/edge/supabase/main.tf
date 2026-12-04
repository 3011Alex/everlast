# Supabase-Projekt in der EU. Schema, Policies und Edge Functions kommen nicht aus OpenTofu, sondern wie lokal aus
# dem Repo (supabase db push / functions deploy, Runbook erster-apply) – eine Quelle für lokal und Cloud.
resource "random_password" "db" {
  length  = 40
  special = false # Passwort steht in Verbindungs-URLs
}

resource "supabase_project" "app" {
  organization_id   = var.organization_id
  name              = "everlast-${var.umgebung}"
  database_password = random_password.db.result
  region            = "eu-central-1"
  instance_size     = var.instance_size

  lifecycle {
    prevent_destroy = true                # Datenbank mit Nutzerdaten
    ignore_changes  = [database_password] # Rotation per Runbook (secrets.md), nicht per Apply
  }
}

# Abweichungen von den Standardwerten, abgestimmt mit supabase/config.jsonc (lokal)
resource "supabase_settings" "app" {
  project_ref = supabase_project.app.id

  api = jsonencode({
    db_schema            = "public,graphql_public"
    db_extra_search_path = "public,extensions"
    max_rows             = 1000
  })

  auth = jsonencode({
    site_url            = "https://${var.hostname}"
    uri_allow_list      = ""
    jwt_exp             = 3600
    password_min_length = 12
    mailer_autoconfirm  = false # Cloud: E-Mail-Bestätigung (lokal aus, damit Tests ohne Postfach laufen)
  })
}
