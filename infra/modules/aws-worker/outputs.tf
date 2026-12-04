output "asg_name" {
  value = aws_autoscaling_group.worker.name
}

output "ssm_pfad" {
  description = "Hier setzt das Runbook die Werte (aws ssm put-parameter --overwrite)."
  value       = local.ssm_pfad
}
