output "supabase_project_ref" {
  value = module.supabase.project_ref
}

output "vercel_project_id" {
  value = module.vercel.project_id
}

output "worker_parameter" {
  description = "Namen der Worker-Parameter, die das Runbook unter worker_ssm_pfad anlegt."
  value       = module.worker.parameter
}

output "worker_ssm_pfad" {
  description = "Hier setzt das Runbook die Laufzeit-Konfiguration des Workers."
  value       = module.worker.ssm_pfad
}
