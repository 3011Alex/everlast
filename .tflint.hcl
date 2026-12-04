# tflint für alle OpenTofu-Verzeichnisse (tflint --recursive --config "$PWD/.tflint.hcl").
# Das AWS-Ruleset lädt `tflint --init` von GitHub – Version fest, Signatur prüft tflint selbst (ADR 0002).
config {
  call_module_type = "local"
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
