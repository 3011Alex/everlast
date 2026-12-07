# VPC-Flow-Logs: Schalter an legt Flow-Log, Log-Gruppe und Rolle an; aus legt nichts an – ohne AWS-Konto (mock_provider)
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-central-1:222222222222:log-group:flow" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::222222222222:role/flow" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::222222222222:policy/flow" }
  }
}
mock_provider "cloudflare" {}
mock_provider "vercel" {}
mock_provider "supabase" {}
mock_provider "random" {}

# Hier geht es nur um das Netz; die übrigen Bausteine haben eigene Tests
override_module {
  target = module.worker
}
override_module {
  target = module.vercel
}
override_module {
  target = module.cloudflare
}
override_module {
  target  = module.supabase
  outputs = { url = "https://beispiel.supabase.co" }
}

variables {
  umgebung                 = "dev"
  konto_id                 = "222222222222"
  vpc_cidr                 = "10.10.0.0/16"
  hostname                 = "dev.notebook.example.com"
  zone_name                = "example.com"
  cloudflare_zone_id       = "023e105f4ecef8ad9ca31a8372d0c353"
  supabase_organization_id = "beispiel-org"
  llm_base_url             = "https://inferenz.example.com"
  chat_model               = "gemma4:31b"
  worker_image             = "ghcr.io/3011alex/everlast-worker@sha256:0000000000000000000000000000000000000000000000000000000000000000"
}

run "flow_logs_mit_konto" {
  command = apply

  variables {
    flow_logs = true
  }

  assert {
    condition     = module.netz.vpc_flow_log_id != null && module.netz.vpc_flow_log_cloudwatch_iam_role_arn != null && module.netz.vpc_flow_log_destination_arn != null
    error_message = "Mit Konto gehören VPC-Flow-Logs nach CloudWatch dazu"
  }
}

run "ohne_konto_keine_flow_logs" {
  command = apply

  variables {
    flow_logs = false
  }

  assert {
    condition     = module.netz.vpc_flow_log_id == null
    error_message = "Beim Plan ohne Konto keine Flow-Logs (bräuchten aws_caller_identity)"
  }
}
