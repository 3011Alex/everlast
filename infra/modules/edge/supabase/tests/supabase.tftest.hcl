mock_provider "supabase" {
  mock_resource "supabase_project" {
    defaults = { id = "abcdefghijklmnopqrst" }
  }
}

variables {
  umgebung        = "dev"
  organization_id = "beispiel-org"
  hostname        = "dev.notebook.example.com"
}

run "projekt" {
  command = plan

  assert {
    condition     = supabase_project.app.region == "eu-central-1"
    error_message = "Daten in der EU"
  }

  assert {
    condition     = jsondecode(supabase_settings.app.auth).site_url == "https://dev.notebook.example.com"
    error_message = "Anmelde-Redirect nur auf die eigene Domain"
  }

  assert {
    condition     = jsondecode(supabase_settings.app.auth).mailer_autoconfirm == false
    error_message = "Cloud: E-Mail-Bestätigung an"
  }
}
