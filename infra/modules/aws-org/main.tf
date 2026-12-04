# AWS-Organisation als Code (Management-Konto): Konten, OUs, Guardrails (SCPs), zentrale Root-Verwaltung,
# Anmeldung über Identity Center, Organisations-Trail und Budget. Bewusst ohne Control Tower (ADR 0008).
# SCPs wirken NICHT auf das Management-Konto – dort laufen nur Organisation, Identity Center und Billing.

resource "aws_organizations_organization" "org" {
  feature_set          = "ALL"
  enabled_policy_types = ["SERVICE_CONTROL_POLICY"]
  aws_service_access_principals = [
    "cloudtrail.amazonaws.com", # Organisations-Trail
    "iam.amazonaws.com",        # zentrale Root-Verwaltung
    "sso.amazonaws.com",        # Identity Center
  ]

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  root_id = aws_organizations_organization.org.roots[0].id
}

# Zwei OUs genügen: Security (Logs, Audit) und Workloads (dev, prod). Weitere erst, wenn eigene SCPs sie brauchen.
resource "aws_organizations_organizational_unit" "ou" {
  for_each  = toset(["Security", "Workloads"])
  name      = each.key
  parent_id = local.root_id
}

resource "aws_organizations_account" "konto" {
  for_each = var.konten

  name              = each.key
  email             = each.value.email
  parent_id         = aws_organizations_organizational_unit.ou[each.value.ou].id
  close_on_deletion = false # ein Konto zu schließen ist eine bewusste Handlung, nie ein Nebeneffekt von destroy

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [role_name] # nur beim Anlegen relevant
  }
}

# ── Guardrails ────────────────────────────────────────────────────────────────────────────────────
# Regionen: nur die erlaubten (EU). Ausgenommen sind globale Dienste, die technisch über us-east-1 laufen.
# Liste aus aws-samples/service-control-policy-examples (Region-controls, Stand d6e8a43), ohne Ausnahme-Rolle:
# Auch Administratoren arbeiten nur in der EU.
resource "aws_organizations_policy" "regionen" {
  name        = "nur-eu-regionen"
  description = "Verweigert alles außerhalb der erlaubten Regionen (außer globalen Diensten)"
  type        = "SERVICE_CONTROL_POLICY"
  content = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "NurErlaubteRegionen"
      Effect    = "Deny"
      NotAction = local.globale_dienste
      Resource  = "*"
      Condition = { StringNotEquals = { "aws:RequestedRegion" = var.regionen } }
    }]
  })
}

# Grundschutz: Konten bleiben in der Organisation (sonst gälten die SCPs nicht mehr) und es gibt keine IAM-Nutzer
# mit langlebigen Schlüsseln – Menschen melden sich über Identity Center an, Maschinen per Rolle/OIDC.
resource "aws_organizations_policy" "grundschutz" {
  name        = "grundschutz"
  description = "Organisation nicht verlassen, keine IAM-Nutzer und Access-Keys"
  type        = "SERVICE_CONTROL_POLICY"
  content = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "OrganisationNichtVerlassen"
        Effect   = "Deny"
        Action   = ["organizations:LeaveOrganization"]
        Resource = "*"
      },
      {
        Sid      = "KeineLanglebigenSchluessel"
        Effect   = "Deny"
        Action   = ["iam:CreateUser", "iam:CreateAccessKey", "iam:CreateLoginProfile"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_organizations_policy_attachment" "root" {
  for_each  = { regionen = aws_organizations_policy.regionen.id, grundschutz = aws_organizations_policy.grundschutz.id }
  policy_id = each.value
  target_id = local.root_id
}

# Root-Zugänge der Member-Konten zentral verwalten: keine Root-Passwörter/MFA je Konto, privilegierte Root-Aktionen
# nur kurzzeitig vom Management-Konto aus
resource "aws_iam_organizations_features" "root" {
  enabled_features = ["RootCredentialsManagement", "RootSessions"]
  depends_on       = [aws_organizations_organization.org]
}

# ── Anmeldung: Identity Center ────────────────────────────────────────────────────────────────────
# Die Instanz wird einmalig in der Konsole aktiviert (Runbook); ARN und Identity-Store-ID kommen als Variablen –
# eine Data Source bräuchte API-Zugriff schon beim Plan.
resource "aws_identitystore_group" "gruppe" {
  for_each          = { plattform-admins = "Plattform-Team: Administrator in allen Konten", entwickler = "Ansehen in dev und prod (ohne Daten und Geheimnisse)" }
  identity_store_id = var.identity_center.identity_store_id
  display_name      = each.key
  description       = each.value
}

resource "aws_ssoadmin_permission_set" "set" {
  for_each = {
    Administrator = "PT1H" # kurz: Admin-Sitzungen laufen nach einer Stunde ab
    ViewOnly      = "PT8H"
  }
  name             = each.key
  instance_arn     = var.identity_center.instance_arn
  session_duration = each.value
}

resource "aws_ssoadmin_managed_policy_attachment" "set" {
  # ViewOnly statt ReadOnly: ReadOnlyAccess liest auch Objekte, SSM-Parameter und Secrets (z. B. DB-Passwörter)
  for_each           = { Administrator = "AdministratorAccess", ViewOnly = "job-function/ViewOnlyAccess" }
  instance_arn       = var.identity_center.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.set[each.key].arn
  managed_policy_arn = "arn:aws:iam::aws:policy/${each.value}"
}

locals {
  zuweisungen = merge(
    { for k, _ in var.konten : "plattform-admins/${k}" => { gruppe = "plattform-admins", konto = k, set = "Administrator" } },
    { for k in ["dev", "prod"] : "entwickler/${k}" => { gruppe = "entwickler", konto = k, set = "ViewOnly" } if contains(keys(var.konten), k) },
  )
}

resource "aws_ssoadmin_account_assignment" "zuweisung" {
  for_each           = local.zuweisungen
  instance_arn       = var.identity_center.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.set[each.value.set].arn
  principal_type     = "GROUP"
  principal_id       = aws_identitystore_group.gruppe[each.value.gruppe].group_id
  target_type        = "AWS_ACCOUNT"
  target_id          = aws_organizations_account.konto[each.value.konto].id
}

# ── Organisations-Trail ───────────────────────────────────────────────────────────────────────────
# Schreibt in den Bucket im Log-Archiv-Konto (Modul aws-log-archive). Dieses Konto entsteht erst hier – deshalb
# zweistufig: erst ohne Trail (trail = null), dann log-archive anwenden, dann mit Trail (Runbook erster-apply.md).
# Member-Konten können einen Organisations-Trail weder ändern noch löschen; eine eigene SCP dafür ist unnötig.
resource "aws_cloudtrail" "org" {
  count = var.trail == null ? 0 : 1

  name                          = var.trail_name
  s3_bucket_name                = var.trail.bucket
  kms_key_id                    = var.trail.kms_key_arn
  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  depends_on = [aws_organizations_organization.org]
}

# ── Kosten ────────────────────────────────────────────────────────────────────────────────────────
resource "aws_budgets_budget" "monat" {
  name         = "organisation-monat"
  budget_type  = "COST"
  limit_amount = tostring(var.budget.limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget.email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget.email]
  }
}
