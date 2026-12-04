output "project_ref" {
  value = supabase_project.app.id
}

output "url" {
  value = "https://${supabase_project.app.id}.supabase.co"
}
