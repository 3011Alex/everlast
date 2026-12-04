output "organization_id" {
  value = aws_organizations_organization.org.id
}

output "konto_ids" {
  value = { for k, v in aws_organizations_account.konto : k => v.id }
}
