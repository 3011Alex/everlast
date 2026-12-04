output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}

output "state_kms_key_arn" {
  value = aws_kms_key.state.arn
}

output "plan_role_arn" {
  description = "Als Repo-Variable AWS_PLAN_ROLE_ARN eintragen."
  value       = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  description = "Als Repo-Variable AWS_APPLY_ROLE_ARN eintragen."
  value       = aws_iam_role.apply.arn
}
