# DNS bei Cloudflare, Auslieferung und TLS bei Vercel. Bewusst DNS-only (proxied = false): Vor Vercel geschaltet
# würde Cloudflare Vercels eigene Firewall, Zertifikatsausstellung und Edge-Cache doppeln (ADR 0010). Rate-Limit
# und WAF übernimmt die Vercel-Firewall (modules/edge/vercel).
resource "cloudflare_dns_record" "app" {
  zone_id = var.zone_id
  name    = var.hostname
  type    = "CNAME"
  content = var.vercel_ziel
  proxied = false
  ttl     = 300
  comment = "everlast ${var.umgebung} – verwaltet von OpenTofu"
}

# CAA an der Zonen-Spitze (neben einem CNAME sind keine weiteren Einträge erlaubt): Zertifikate für die Domain
# darf nur Let's Encrypt ausstellen (das nutzt Vercel), Wildcards niemand. Setzt voraus, dass die Domain nur
# diesem Projekt gehört – sonst caa = false.
resource "cloudflare_dns_record" "caa" {
  for_each = var.caa ? { issue = "letsencrypt.org", issuewild = ";" } : {}
  zone_id  = var.zone_id
  name     = var.zone_name
  type     = "CAA"
  ttl      = 3600
  data = {
    flags = 0
    tag   = each.key
    value = each.value
  }
}
