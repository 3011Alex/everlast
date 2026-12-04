# Guardrails der Organisation – ohne AWS-Konto (mock_provider, nur Plan)
mock_provider "aws" {
  mock_resource "aws_organizations_organization" {
    defaults = {
      id    = "o-abcdef1234"
      roots = [{ id = "r-ab12", arn = "arn:aws:organizations::111111111111:root/o-abcdef1234/r-ab12", name = "Root", policy_types = [] }]
    }
  }
  # Zufallswerte der Mocks bestehen die Formatprüfungen des Providers nicht
  mock_resource "aws_organizations_organizational_unit" {
    defaults = { id = "ou-ab12-abcdefgh" }
  }
  mock_resource "aws_organizations_account" {
    defaults = { id = "222222222222" }
  }
  mock_resource "aws_identitystore_group" {
    defaults = { group_id = "00000000-0000-0000-0000-000000000000" }
  }
  mock_resource "aws_ssoadmin_permission_set" {
    defaults = { arn = "arn:aws:sso:::permissionSet/ssoins-0000000000000000/ps-0000000000000000" }
  }
}

variables {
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
  budget = { limit_usd = 50, email = "aws+budget@example.com" }
}

run "guardrails" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_organizations_policy.regionen.content).Statement[0].Effect == "Deny" &&
      jsondecode(aws_organizations_policy.regionen.content).Statement[0].Condition.StringNotEquals["aws:RequestedRegion"] == ["eu-central-1", "eu-west-1"]
    )
    error_message = "Regionen-SCP verweigert alles außerhalb von eu-central-1/eu-west-1"
  }

  # Ohne diese Ausnahmen wären IAM, STS (Rollen annehmen), KMS und Organizations auch in der EU blockiert
  assert {
    condition = alltrue([for a in ["iam:*", "sts:*", "kms:*", "organizations:*", "support:*"] :
    contains(jsondecode(aws_organizations_policy.regionen.content).Statement[0].NotAction, a)])
    error_message = "Globale Dienste sind von der Regionen-SCP ausgenommen"
  }

  assert {
    condition = alltrue([for a in ["organizations:LeaveOrganization", "iam:CreateUser", "iam:CreateAccessKey"] :
    contains(flatten([for s in jsondecode(aws_organizations_policy.grundschutz.content).Statement : s.Action if s.Effect == "Deny"]), a)])
    error_message = "Grundschutz verweigert Verlassen der Organisation, IAM-Nutzer und Access-Keys"
  }

  assert {
    condition     = toset([for a in aws_organizations_policy_attachment.root : a.target_id]) == toset(["r-ab12"])
    error_message = "Beide SCPs hängen an der Root (gelten für alle Member-Konten)"
  }

  assert {
    condition     = toset(aws_iam_organizations_features.root.enabled_features) == toset(["RootCredentialsManagement", "RootSessions"])
    error_message = "Root-Zugänge zentral verwaltet"
  }

  assert {
    condition     = aws_ssoadmin_permission_set.set["Administrator"].session_duration == "PT1H"
    error_message = "Admin-Sitzungen laufen nach einer Stunde ab"
  }

  assert {
    condition = (
      alltrue([for k, z in local.zuweisungen : z.set == "ViewOnly" if z.gruppe == "entwickler"]) &&
      aws_ssoadmin_managed_policy_attachment.set["ViewOnly"].managed_policy_arn == "arn:aws:iam::aws:policy/job-function/ViewOnlyAccess"
    )
    error_message = "Entwickler sehen nur Metadaten (keine Objekte, Parameter, Secrets)"
  }

  assert {
    condition     = alltrue([for k in aws_organizations_account.konto : k.close_on_deletion == false])
    error_message = "destroy schließt nie ein Konto"
  }

  assert {
    condition     = length(aws_cloudtrail.org) == 0
    error_message = "Ohne Log-Archiv (erster Durchlauf) noch kein Trail"
  }
}

run "mit_trail" {
  command = plan

  variables {
    trail = {
      bucket      = "everlast-org-trail"
      kms_key_arn = "arn:aws:kms:eu-central-1:222222222222:key/00000000-0000-0000-0000-000000000000"
    }
  }

  assert {
    condition = (
      aws_cloudtrail.org[0].is_organization_trail && aws_cloudtrail.org[0].is_multi_region_trail &&
      aws_cloudtrail.org[0].enable_log_file_validation && aws_cloudtrail.org[0].kms_key_id != null
    )
    error_message = "Organisations-Trail: alle Konten und Regionen, Integritätsprüfung, KMS"
  }
}

run "nur_eu" {
  command = plan

  variables {
    regionen = ["eu-central-1", "us-east-1"]
  }

  expect_failures = [var.regionen]
}

run "unbekannte_ou" {
  command = plan

  variables {
    konten = { sandbox = { email = "aws+sandbox@example.com", ou = "Sandbox" } }
  }

  expect_failures = [var.konten]
}
