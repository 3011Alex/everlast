# Eine Cloud-Umgebung (dev oder prod) aus den Bausteinen: Netz und Worker in AWS, App auf Vercel, DNS bei
# Cloudflare, Datenbank/Auth/Storage bei Supabase. live/dev und live/prod unterscheiden sich nur in den Werten.

module "netz" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name            = "${var.name}-${var.umgebung}"
  cidr            = var.vpc_cidr
  azs             = ["${var.region}a", "${var.region}b"]
  private_subnets = [cidrsubnet(var.vpc_cidr, 8, 1), cidrsubnet(var.vpc_cidr, 8, 2)]
  public_subnets  = [cidrsubnet(var.vpc_cidr, 8, 101), cidrsubnet(var.vpc_cidr, 8, 102)]

  # Ausgehend für die Worker (GHCR, Supabase, SSM). Ein NAT-Gateway genügt: Fällt die Zone aus, stockt nur der
  # Ingest (Queue puffert), die App läuft auf Vercel weiter. Zwei kosten das Doppelte.
  enable_nat_gateway = true
  single_nat_gateway = true

  # Default-SG ohne Regeln (nichts landet versehentlich in einer offenen Gruppe)
  manage_default_security_group = true
  default_security_group_egress = []

  # VPC-Flow-Logs (abgelehnter und angenommener Verkehr) nach CloudWatch, für die Analyse nach einem Vorfall. Nur
  # beim Plan ohne Konto aus: Das Modul fragt dafür die Konto-ID ab (aws_caller_identity), ADR 0008.
  enable_flow_log                                 = var.flow_logs
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_traffic_type                           = "ALL"
  flow_log_cloudwatch_log_group_retention_in_days = 90
  # Nur VPC-Flow-Logs dieses Kontos dürfen die Rolle übernehmen (Schutz gegen „Confused Deputy“)
  flow_log_cloudwatch_iam_role_conditions = [
    { test = "StringEquals", variable = "aws:SourceAccount", values = [var.konto_id] },
    { test = "ArnLike", variable = "aws:SourceArn", values = ["arn:aws:ec2:${var.region}:${var.konto_id}:vpc-flow-log/*"] },
  ]
}

module "supabase" {
  source = "../edge/supabase"

  umgebung        = var.umgebung
  organization_id = var.supabase_organization_id
  hostname        = var.hostname
  instance_size   = var.supabase_instance_size
}

module "vercel" {
  source = "../edge/vercel"

  umgebung                 = var.umgebung
  team_id                  = var.vercel_team_id
  hostname                 = var.hostname
  supabase_url             = module.supabase.url
  supabase_publishable_key = var.supabase_publishable_key
  llm_base_url             = var.llm_base_url
  chat_model               = var.chat_model
  embed_model              = var.embed_model
  sentry_dsn               = var.sentry_dsn
}

module "cloudflare" {
  source = "../edge/cloudflare"

  umgebung  = var.umgebung
  zone_id   = var.cloudflare_zone_id
  zone_name = var.zone_name
  hostname  = var.hostname
  caa       = var.caa
}

module "worker" {
  source = "../aws-worker"

  name          = var.name
  umgebung      = var.umgebung
  konto_id      = var.konto_id
  region        = var.region
  vpc_id        = module.netz.vpc_id
  subnet_ids    = module.netz.private_subnets
  worker_image  = var.worker_image
  anzahl        = var.worker_anzahl
  instance_type = var.worker_instance_type
  alarm_email   = var.alarm_email
}
