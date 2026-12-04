output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}

output "state_kms_key_arn" {
  value = aws_kms_key.state.arn
}

output "plan_role_arn" {
  description = "Für einen PR-Plan gegen den echten State (in infra.yml noch nicht vorgesehen, ADR 0008)."
  value       = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  description = "Als Repo-Variable AWS_APPLY_ROLE_ARN eintragen (aktiviert die Apply-Jobs in infra.yml)."
  value       = aws_iam_role.apply.arn
}
