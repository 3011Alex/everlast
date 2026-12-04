mock_provider "cloudflare" {}

variables {
  umgebung  = "dev"
  zone_id   = "023e105f4ecef8ad9ca31a8372d0c353"
  zone_name = "example.com"
  hostname  = "dev.notebook.example.com"
}

run "nur_dns" {
  command = plan

  assert {
    condition     = cloudflare_dns_record.app.proxied == false && cloudflare_dns_record.app.content == "cname.vercel-dns.com"
    error_message = "DNS-only auf Vercel"
  }

  assert {
    condition = (
      cloudflare_dns_record.caa["issue"].data.value == "letsencrypt.org" &&
      cloudflare_dns_record.caa["issuewild"].data.value == ";"
    )
    error_message = "CAA: nur Let's Encrypt, keine Wildcards"
  }
}

run "ohne_caa" {
  command = plan

  variables {
    caa = false
  }

  assert {
    condition     = length(cloudflare_dns_record.caa) == 0
    error_message = "caa = false setzt keine CAA-Einträge"
  }
}

run "fremde_zone" {
  command = plan

  variables {
    hostname = "notebook.example.org"
  }

  expect_failures = [var.hostname]
}
