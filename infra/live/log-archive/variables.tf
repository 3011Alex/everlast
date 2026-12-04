variable "konto_rolle_arn" {
  description = "arn:aws:iam::<log-archive-id>:role/OrganizationAccountAccessRole"
  type        = string
}

variable "account_id" {
  type = string
}

variable "management_account_id" {
  type = string
}

variable "organization_id" {
  type = string
}
