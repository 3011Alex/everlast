# Sicherheitsinvarianten des Bootstraps – ohne AWS-Konto (mock_provider). Was Trivy schon prüft (Public Access
# Block, Verschlüsselung, Versionierung), steht hier nicht noch einmal.
mock_provider "aws" {
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::111111111111:oidc-provider/token.actions.githubusercontent.com" }
  }
}

variables {
  state_bucket = "everlast-tofu-state-test"
  github_repo  = "3011Alex/everlast"
}

run "oidc_vertrauen_exakt" {
  command = plan

  assert {
    condition = jsondecode(aws_iam_role.plan.assume_role_policy).Statement[0].Condition.StringEquals == {
      "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
      "token.actions.githubusercontent.com:sub" = "repo:3011Alex/everlast:pull_request"
    }
    error_message = "Plan-Rolle: nur Pull Requests dieses Repos, Audience sts.amazonaws.com"
  }

  assert {
    condition = jsondecode(aws_iam_role.apply.assume_role_policy).Statement[0].Condition.StringEquals == {
      "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
      "token.actions.githubusercontent.com:sub" = "repo:3011Alex/everlast:environment:aws-management"
    }
    error_message = "Apply-Rolle: nur das Environment aws-management dieses Repos"
  }

  # Genau ein Statement, keine Wildcard-Bedingung (StringLike) – sie würde z. B. jeden Branch oder jedes Repo des
  # Owners zulassen
  assert {
    condition = alltrue([for r in [aws_iam_role.plan, aws_iam_role.apply] :
      length(jsondecode(r.assume_role_policy).Statement) == 1 &&
    alltrue([for s in jsondecode(r.assume_role_policy).Statement : !can(s.Condition.StringLike)])])
    error_message = "Vertrauensrichtlinien: ein Statement, ohne StringLike"
  }

  assert {
    condition     = aws_iam_role_policy_attachment.plan_lesen.policy_arn == "arn:aws:iam::aws:policy/ReadOnlyAccess"
    error_message = "Plan-Rolle darf nur lesen"
  }

  assert {
    condition = anytrue([for s in jsondecode(aws_iam_role_policy.plan_state.policy).Statement :
      s.Effect == "Deny" && contains(s.Action, "s3:GetObject") && contains(s.Action, "s3:GetObjectVersion") &&
      length(setsubtract([for r in ["dev", "prod", "log-archive"] : "${aws_s3_bucket.state.arn}/${r}/*"], s.Resource)) == 0
    ])
    error_message = "Plan-Rolle darf die States von dev, prod und log-archive nicht lesen (auch keine alten Versionen)"
  }

  assert {
    condition     = aws_kms_key.state.enable_key_rotation
    error_message = "State-Schlüssel rotiert jährlich"
  }

  assert {
    condition     = jsondecode(aws_s3_bucket_policy.state.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false"
    error_message = "State-Bucket verweigert Zugriffe ohne TLS"
  }
}

run "repo_ohne_wildcard" {
  command = plan

  variables {
    github_repo = "3011Alex/*"
  }

  expect_failures = [var.github_repo]
}
