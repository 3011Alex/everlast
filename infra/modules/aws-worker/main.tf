# Ingest-Worker in der Cloud: Auto Scaling Group fester Größe in privaten Subnetzen. Kein eingehender Port, keine
# öffentliche IP, kein SSH-Schlüssel – Zugriff nur über SSM Session Manager. Der Host wird beim Start gehärtet
# (infra/hardening/harden.sh) und startet den Worker als Container per Digest (unveränderlich, im Release-Workflow
# signiert und geprüft). Ein neues Image = neues Launch-Template = rollierender Instance Refresh.

locals {
  ssm_pfad = "/${var.name}/${var.umgebung}/worker"
  # Laufzeit-Konfiguration des Workers (wie lokal, ADR 0005). Anlegen und Werte setzen nur per Runbook, nie OpenTofu
  parameter = ["PGHOST", "PGPORT", "PGDATABASE", "PGUSER", "PGPASSWORD", "LLM_BASE_URL", "EMBED_MODEL",
  "CHAT_MODEL", "STORAGE_ORIGIN", "SENTRY_DSN", "SUPABASE_CA_B64"]
  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    # komprimiert: user_data darf höchstens 16 KB groß sein
    harden_gz    = base64gzip(file("${path.module}/../../hardening/harden.sh"))
    pruefen_gz   = base64gzip(file("${path.module}/../../hardening/pruefen.sh"))
    region       = var.region
    ssm_pfad     = local.ssm_pfad
    worker_image = var.worker_image
    umgebung     = var.umgebung
  })
}

# ── Eigener Schlüssel für Parameter und Alarm-Topic ─────────────────────────────────────────────
# Nicht die AWS-verwalteten Schlüssel: Mit aws/sns könnten CloudWatch-Alarme das Topic nicht beliefern (dessen
# Key-Policy lässt CloudWatch nicht zu), und aws/ssm dürfte jede Rolle des Kontos über SSM nutzen.
resource "aws_kms_key" "worker" {
  description             = "${var.name}-${var.umgebung}-worker: SSM-Parameter und Alarm-Topic"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "KontoVerwaltetPerIAM"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${var.konto_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "CloudWatchAlarmeAnsTopic"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource  = "*"
        Condition = { StringEquals = { "aws:SourceAccount" = var.konto_id } }
      },
    ]
  })
}

resource "aws_kms_alias" "worker" {
  name          = "alias/${var.name}-${var.umgebung}-worker"
  target_key_id = aws_kms_key.worker.key_id
}

# ── Konfiguration und Geheimnisse ────────────────────────────────────────────────────────────────
# Die SSM-Parameter (local.parameter) legt das Runbook an, nicht OpenTofu: Verwaltete SecureStrings liest der
# Provider beim Refresh entschlüsselt in den State, auch mit ignore_changes. Rechte und Schlüssel gelten pro Pfad.

# ── Rechte der Instanz ───────────────────────────────────────────────────────────────────────────
resource "aws_iam_role" "worker" {
  name = "${var.name}-${var.umgebung}-worker"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Die Core-Policy erlaubt auch ssm:GetParameter(s) auf alle Parameter des Kontos. Das ist hinnehmbar, weil jede
# Umgebung ein eigenes Konto hat; entschlüsseln kann die Instanz ohnehin nur mit ihrem eigenen Schlüssel.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.worker.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" # Session Manager statt SSH
}

resource "aws_iam_role_policy" "parameter" {
  name = "eigene-parameter-lesen"
  role = aws_iam_role.worker.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ssm:GetParametersByPath", "ssm:GetParameters"]
        Resource = ["arn:aws:ssm:${var.region}:${var.konto_id}:parameter${local.ssm_pfad}", "arn:aws:ssm:${var.region}:${var.konto_id}:parameter${local.ssm_pfad}/*"]
      },
      {
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource  = aws_kms_key.worker.arn
        Condition = { StringEquals = { "kms:ViaService" = "ssm.${var.region}.amazonaws.com" } }
      },
      {
        # Gesundheitsmeldung (cloud-init.yaml.tftpl): nur an die eigene Auto Scaling Group
        Effect   = "Allow"
        Action   = "autoscaling:SetInstanceHealth"
        Resource = "arn:aws:autoscaling:${var.region}:${var.konto_id}:autoScalingGroup:*:autoScalingGroupName/${var.name}-${var.umgebung}-worker"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "worker" {
  name = aws_iam_role.worker.name
  role = aws_iam_role.worker.name
}

# ── Netz: nichts eingehend, ausgehend nur das Nötige ─────────────────────────────────────────────
# Ziele ohne feste Adressen (Supabase-Pooler, GHCR, SSM, Ubuntu-Mirrors) → 0.0.0.0/0, dafür nur drei Ports.
# Port 80: Ubuntu-Paketquellen der EC2-Mirrors (Pakete sind per GPG signiert). Deshalb die Trivy-Ausnahme unten.
resource "aws_security_group" "worker" {
  name        = "${var.name}-${var.umgebung}-worker"
  description = "Worker: kein Ingress; Egress HTTPS, HTTP (Pakete), Postgres (Supabase-Pooler)"
  vpc_id      = var.vpc_id
}

#trivy:ignore:AVD-AWS-0104 -- Egress ins Internet ist gewollt (s. o.), eingeschränkt auf drei Ports
resource "aws_vpc_security_group_egress_rule" "worker" {
  for_each          = { https = 443, http = 80, postgres = 5432 }
  security_group_id = aws_security_group.worker.id
  description       = each.key
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0"
}

# ── Instanzen ────────────────────────────────────────────────────────────────────────────────────
resource "aws_launch_template" "worker" {
  name_prefix = "${var.name}-${var.umgebung}-worker-"
  # Aktuelles Ubuntu 24.04 von Canonical, beim Start aufgelöst (keine Data Source, kein API-Aufruf beim Plan).
  # Neue Instanzen bekommen so immer das aktuelle Image; laufende erst beim nächsten Instance Refresh.
  image_id               = "resolve:ssm:/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
  instance_type          = var.instance_type
  update_default_version = true
  user_data              = base64gzip(local.user_data) # cloud-init erkennt gzip; Grenze sind 16 KB Bytes

  iam_instance_profile {
    arn = aws_iam_instance_profile.worker.arn
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.worker.id]
    delete_on_termination       = true
  }

  # IMDSv2 mit Hop-Limit 1: Nur der Host erreicht die Instanz-Metadaten (Rollen-Zugangsdaten), Container nicht
  # Fährt die Instanz sich selbst herunter (gescheiterte Härtung, cloud-init.yaml.tftpl), wird sie beendet und ersetzt
  instance_initiated_shutdown_behavior = "terminate"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = true
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.name}-${var.umgebung}-worker" }
  }
}

# Feste Größe: Skalierung nach Queue-Tiefe ist der nächste Schritt (docs/scaling.md). Instance Refresh tauscht
# bei neuem Launch-Template (neues Image) rollierend: erst neue Instanzen, dann die alten beenden (100–200 %). Melden
# sich neue als ungesund (Gesundheitsmeldung in cloud-init.yaml.tftpl), scheitert der Refresh und rollt zurück.
# Der Worker gibt beim Stoppen seine Nachricht frei (pgmq).
resource "aws_autoscaling_group" "worker" {
  name                = "${var.name}-${var.umgebung}-worker"
  min_size            = var.anzahl
  max_size            = 2 * var.anzahl # Platz für den Instance Refresh (neue vor alten); ohne Skalierungsregeln bleibt es bei desired
  desired_capacity    = var.anzahl
  vpc_zone_identifier = var.subnet_ids
  health_check_type   = "EC2"
  # Meldungen der Instanz zählen erst nach dem Start (Timer: 5 Minuten, dann drei Fehlversuche)
  health_check_grace_period = 300
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity"]

  launch_template {
    id      = aws_launch_template.worker.id
    version = aws_launch_template.worker.latest_version
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 200
      instance_warmup        = 600 # länger als bis zur ersten möglichen Meldung „ungesund“ (~8 Minuten)
      auto_rollback          = true
    }
  }
}

# ── Alarm: weniger Worker als gewünscht ──────────────────────────────────────────────────────────
# Erfasst auch dauerhaft scheiternde Instanzen (Härtung, Worker), sofern die Ersatzschleife die Zahl lange genug
# unter das Soll drückt. Zuverlässiger wäre ein Alarm auf das Alter der ältesten Nachricht in der Queue (docs/scaling.md).
resource "aws_sns_topic" "alarm" {
  name              = "${var.name}-${var.umgebung}-worker-alarm"
  kms_master_key_id = aws_kms_key.worker.arn
}

resource "aws_sns_topic_subscription" "alarm" {
  count     = var.alarm_email == null ? 0 : 1
  topic_arn = aws_sns_topic.alarm.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

resource "aws_cloudwatch_metric_alarm" "zu_wenige" {
  alarm_name          = "${var.name}-${var.umgebung}-worker-zu-wenige"
  alarm_description   = "Weniger laufende Worker als gewünscht – Ingest stockt"
  namespace           = "AWS/AutoScaling"
  metric_name         = "GroupInServiceInstances"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.worker.name }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 5
  comparison_operator = "LessThanThreshold"
  threshold           = var.anzahl
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alarm.arn]
  ok_actions          = [aws_sns_topic.alarm.arn]
}
