# Beispielwerte für den Plan ohne AWS-Konto (scripts/cloud-plan.sh). Echte Werte nie hier: gitignorierte
# management.auto.tfvars.
konten = {
  log-archive = { email = "aws+log-archive@example.com", ou = "Security" }
  audit       = { email = "aws+audit@example.com", ou = "Security" }
  dev         = { email = "aws+dev@example.com", ou = "Workloads" }
  prod        = { email = "aws+prod@example.com", ou = "Workloads" }
}
identity_center = {
  instance_arn      = "arn:aws:sso:::instance/ssoins-0000000000000000"
  identity_store_id = "d-0000000000"
}
trail = {
  bucket      = "everlast-org-trail"
  kms_key_arn = "arn:aws:kms:eu-central-1:222222222222:key/00000000-0000-0000-0000-000000000000"
}
budget = { limit_usd = 50, email = "aws+budget@example.com" }
