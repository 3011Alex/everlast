output "asg_name" {
  value = aws_autoscaling_group.worker.name
}

output "ssm_pfad" {
  description = "Hier legt das Runbook die Parameter an (aws ssm put-parameter)."
  value       = local.ssm_pfad
}

output "parameter" {
  description = "Namen der Parameter, die das Runbook unter ssm_pfad anlegt."
  value       = local.parameter
}
