# Sicherheitsinvarianten der Worker-Instanzen – ohne AWS-Konto (mock_provider, nur Plan)
mock_provider "aws" {
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::333333333333:instance-profile/everlast-dev-worker" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-0123456789abcdef0" }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:eu-central-1:333333333333:key/00000000-0000-0000-0000-000000000000"
      key_id = "00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:333333333333:everlast-dev-worker-alarm" }
  }
}

variables {
  umgebung     = "dev"
  konto_id     = "333333333333"
  vpc_id       = "vpc-00000000"
  subnet_ids   = ["subnet-00000001", "subnet-00000002"]
  worker_image = "ghcr.io/3011alex/everlast-worker@sha256:0000000000000000000000000000000000000000000000000000000000000000"
}

run "haertung" {
  command = plan

  assert {
    condition     = aws_launch_template.worker.network_interfaces[0].associate_public_ip_address == "false"
    error_message = "Keine öffentliche IP"
  }

  assert {
    condition     = aws_launch_template.worker.key_name == null
    error_message = "Kein SSH-Schlüssel (Zugriff nur über SSM)"
  }

  assert {
    condition = (
      aws_launch_template.worker.metadata_options[0].http_tokens == "required" &&
      aws_launch_template.worker.metadata_options[0].http_put_response_hop_limit == 1
    )
    error_message = "IMDSv2 erzwungen, Hop-Limit 1 (Container erreichen die Metadaten nicht)"
  }

  assert {
    condition     = aws_launch_template.worker.block_device_mappings[0].ebs[0].encrypted == "true"
    error_message = "Datenträger verschlüsselt"
  }

  # Kein Ingress in der Security Group (eigene aws_vpc_security_group_ingress_rule gibt es im Modul nicht)
  assert {
    condition     = length(aws_security_group.worker.ingress) == 0
    error_message = "Security Group ohne Ingress"
  }

  assert {
    condition     = toset([for r in aws_vpc_security_group_egress_rule.worker : r.from_port]) == toset([80, 443, 5432])
    error_message = "Egress nur 80, 443, 5432"
  }

  # Die Inline-Policy nennt nur den eigenen Pfad (die Core-Policy erlaubt mehr, s. main.tf; ein Konto je Umgebung)
  assert {
    condition = alltrue([for r in jsondecode(aws_iam_role_policy.parameter.policy).Statement[0].Resource :
    endswith(r, ":parameter/everlast/dev/worker") || endswith(r, ":parameter/everlast/dev/worker/*")])
    error_message = "SSM-Rechte nur auf /everlast/dev/worker"
  }

  assert {
    condition = (
      aws_autoscaling_group.worker.instance_refresh[0].preferences[0].auto_rollback &&
      aws_autoscaling_group.worker.instance_refresh[0].preferences[0].min_healthy_percentage == 100
    )
    error_message = "Refresh: erst neue Instanzen starten, bei Fehlschlag zurückrollen"
  }

  assert {
    condition     = endswith(jsondecode(aws_iam_role_policy.parameter.policy).Statement[2].Resource, ":autoScalingGroupName/everlast-dev-worker")
    error_message = "Gesundheitsmeldung nur an die eigene Auto Scaling Group"
  }

  assert {
    condition     = aws_kms_key.worker.enable_key_rotation && aws_sns_topic.alarm.kms_master_key_id == aws_kms_key.worker.arn
    error_message = "Alarm-Topic mit eigenem, rotiertem Schlüssel (mit aws/sns kämen Alarme nie an)"
  }

  # CloudWatch darf den Schlüssel nur für Alarme dieses Kontos nutzen
  assert {
    condition = alltrue([for s in jsondecode(aws_kms_key.worker.policy).Statement :
    s.Sid != "CloudWatchAlarmeAnsTopic" || s.Condition.StringEquals["aws:SourceAccount"] == "333333333333"])
    error_message = "CloudWatch-Zugriff auf den Schlüssel an das eigene Konto gebunden"
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.parameter.policy).Statement[1].Resource == aws_kms_key.worker.arn
    error_message = "Instanz entschlüsselt nur mit dem eigenen Schlüssel"
  }

  assert {
    condition     = aws_launch_template.worker.instance_initiated_shutdown_behavior == "terminate"
    error_message = "Gescheiterte Härtung beendet die Instanz (fail-closed)"
  }

  assert {
    condition     = strcontains(local.user_data, "if /usr/local/sbin/harden.sh && /usr/local/sbin/pruefen.sh && /usr/local/sbin/cosign-installieren.sh && /usr/local/sbin/worker-signatur.sh; then") && strcontains(local.user_data, "else systemctl poweroff; fi")
    error_message = "Worker startet erst nach Härtung und Prüfung, sonst fährt die Instanz herunter"
  }

  # Die DB-Verbindung läuft über das Internet: TLS mit Prüfung von Zertifikat und Hostname, sonst kein Start
  assert {
    condition     = strcontains(local.user_data, "-e PGSSLMODE=verify-full") && contains(local.parameter, "SUPABASE_CA_B64")
    error_message = "Worker spricht mit der Datenbank nur per geprüftem TLS"
  }

  assert {
    condition     = length(base64gzip(local.user_data)) * 3 / 4 < 16384
    error_message = "user_data (komprimiert, in Bytes) unter 16 KB (Grenze von EC2)"
  }

  assert {
    condition     = strcontains(local.user_data, var.worker_image)
    error_message = "Worker startet genau das Image per Digest"
  }

  assert {
    condition = (
      strcontains(local.user_data, "cosign verify-attestation --type cyclonedx")
      && strcontains(local.user_data, "--certificate-identity https://github.com/3011Alex/everlast/.github/workflows/release.yml@refs/heads/main")
      && strcontains(local.user_data, "--certificate-oidc-issuer https://token.actions.githubusercontent.com \\\n        ${var.worker_image} >/dev/null")
      && strcontains(local.user_data, "sha256sum -c")
    )
    error_message = "Worker startet nur mit gültiger Signatur des konfigurierten Images aus release.yml auf main"
  }

  # cosign auf dem Host in derselben Version wie lokal und in CI (mise.toml) – sonst driften die Bundle-Formate
  assert {
    condition     = strcontains(local.user_data, "/download/v${regex("cosign = \"([0-9.]+)\"", file("../../../mise.toml"))[0]}/cosign-linux-amd64")
    error_message = "cosign-Version im cloud-init weicht von mise.toml ab (Prüfsumme mit aktualisieren)"
  }
}

run "nur_digest" {
  command = plan

  variables {
    worker_image = "ghcr.io/3011alex/everlast-worker:latest"
  }

  expect_failures = [var.worker_image]
}
