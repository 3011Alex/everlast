# Nur der Trail der eigenen Organisation darf schreiben – ohne AWS-Konto (mock_provider, nur Plan)
mock_provider "aws" {}

variables {
  bucket                = "everlast-org-trail-test"
  account_id            = "222222222222"
  management_account_id = "111111111111"
  organization_id       = "o-abcdef1234"
}

run "nur_eigener_trail" {
  command = plan

  # Jede Erlaubnis für CloudTrail ist an die ARN genau dieses Trails gebunden (sonst könnte ein fremder Trail
  # hierher schreiben – Confused Deputy)
  assert {
    condition = alltrue([for s in jsondecode(aws_s3_bucket_policy.trail.policy).Statement :
      s.Condition.StringEquals["aws:SourceArn"] == "arn:aws:cloudtrail:eu-central-1:111111111111:trail/organisation"
    if s.Effect == "Allow"])
    error_message = "Bucket-Policy: nur der Organisations-Trail aus dem Management-Konto"
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_kms_key.trail.policy).Statement :
      s.Condition.StringEquals["aws:SourceArn"] == "arn:aws:cloudtrail:eu-central-1:111111111111:trail/organisation"
    if try(s.Principal.Service, "") == "cloudtrail.amazonaws.com"])
    error_message = "Schlüssel-Policy: nur der Organisations-Trail"
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.trail.rule[0].expiration[0].days >= 365
    error_message = "Logs mindestens ein Jahr aufbewahren"
  }
}

run "konto_id_format" {
  command = plan

  variables {
    account_id = "log-archive"
  }

  expect_failures = [var.account_id]
}
