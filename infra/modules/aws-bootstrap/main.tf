# Bootstrap im Management-Konto: verschlüsselter State-Bucket für alle Cloud-Roots und OIDC-Rollen für GitHub
# Actions (keine langlebigen Access-Keys). Wird einmalig von Hand angewendet (docs/runbooks/erster-apply.md),
# danach nur noch über CI.

# ── State ─────────────────────────────────────────────────────────────────────────────────────────
resource "aws_kms_key" "state" {
  description             = "OpenTofu-State ${var.name}"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.name}-tofu-state"
  target_key_id = aws_kms_key.state.key_id
}

# Kein S3-Zugriffs-Logging (Trivy AWS-0089): Es bräuchte einen eigenen Log-Bucket, der wieder einen bräuchte.
# Wer den State liest, steht als Rollenübernahme im Organisations-Trail; Objektzugriffe einzeln protokollieren
# S3-Data-Events im Trail – für echten Betrieb nachziehen (ADR 0008).
#trivy:ignore:AVD-AWS-0089
resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled" # ein kaputter State lässt sich aus der Vorversion holen
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "NurTLS"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    id     = "alte-versionen"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

# ── GitHub Actions per OIDC ───────────────────────────────────────────────────────────────────────
# Kein Thumbprint nötig: AWS prüft das Zertifikat von token.actions.githubusercontent.com selbst.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  # States, die die Plan-Rolle lesen darf: ohne Geheimnisse und im Management-Konto. dev und prod enthalten das
  # Supabase-DB-Passwort und das Vercel-Bypass-Secret; Member-Konten plant sie ohnehin nicht.
  lesbare_states = ["bootstrap", "management"]

  # Wer die Rolle annehmen darf, legt allein der sub-Claim fest – exakt (StringEquals), nie mit Wildcards
  vertrauen = { for rolle, sub in {
    plan = "repo:${var.github_repo}:pull_request" # Plan in Pull Requests
    # Apply nur aus dem Environment aws-management (Freigabe, nur main). Eigener Name, damit kein App-Deployment
    # (Environments prod o. ä.) diese Rolle annehmen kann; anlegen, bevor die Rolle existiert (Runbook)
    apply = "repo:${var.github_repo}:environment:aws-management"
    } : rolle => jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            "token.actions.githubusercontent.com:sub" = sub
          }
        }
      }]
  }) }
}

# Plan: liest fast alles (State nur von bootstrap und management), schreibt nichts. Läuft mit -lock=false (kein Lockfile im Bucket nötig). Wer einen PR aus einem
# Branch dieses Repos öffnet, kommt an die Rolle (ADR 0008) – deshalb liest sie nur die States ohne Geheimnisse.
resource "aws_iam_role" "plan" {
  name                 = "${var.name}-tofu-plan"
  assume_role_policy   = local.vertrauen.plan
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_lesen" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "plan_state" {
  name = "state-entschluesseln"
  role = aws_iam_role.plan.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = aws_kms_key.state.arn
      },
      {
        # Freigabeliste: Objekte lesen nur in den States ohne Geheimnisse. Ein expliziter Deny schlägt das Allow aus
        # ReadOnlyAccess – für jeden anderen Pfad, jeden neuen Root, alte Versionen und andere Buckets im Konto.
        Sid         = "NurStatesOhneGeheimnisse"
        Effect      = "Deny"
        Action      = ["s3:GetObject*"]
        NotResource = [for root in local.lesbare_states : "${aws_s3_bucket.state.arn}/${root}/*"]
      },
    ]
  })
}

# Apply: Administrator im Management-Konto (Organisation, Identity Center, Trail brauchen weitreichende Rechte).
# Schutz liegt im Vertrauen: nur Environment aws-management. Dass es nur von main deployt und eine Freigabe
# verlangt, ist eine GitHub-Einstellung, nicht Teil dieses Codes (Runbook erster-apply.md, Schritt 1).
resource "aws_iam_role" "apply" {
  name                 = "${var.name}-tofu-apply"
  assume_role_policy   = local.vertrauen.apply
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "apply_admin" {
  role       = aws_iam_role.apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
