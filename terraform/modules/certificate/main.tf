# The load balancer's certificate, in order of preference:
# Let's Encrypt (DNS-01 on the OCI zone) > supplied PEM files > self-signed.
terraform {
  required_providers {
    tls  = { source = "hashicorp/tls" }
    acme = { source = "vancluever/acme" }
  }
}

variable "region" { type = string }
variable "compartment_ocid" { type = string }
variable "domain_name" { type = string }
variable "letsencrypt" { type = bool }
variable "acme_email" { type = string }
variable "nameservers" { type = list(string) } # the zone's own nameservers, so resolver caches can't delay the check
variable "tls_cert_file" { type = string }
variable "tls_key_file" { type = string }

locals {
  use_le   = var.letsencrypt && var.domain_name != ""
  own_cert = !local.use_le && var.tls_cert_file != ""
  # ponytail: reads the DEFAULT profile of ~/.oci/config; switch to explicit variables if you use several profiles
  oci_cfg = local.use_le ? file(pathexpand("~/.oci/config")) : ""
}

resource "tls_private_key" "acme_account" {
  count       = local.use_le ? 1 : 0
  algorithm   = "ECDSA"
  ecdsa_curve = "P256" # the default P224 is rejected by the ACME client
}

resource "acme_registration" "this" {
  count           = local.use_le ? 1 : 0
  account_key_pem = tls_private_key.acme_account[0].private_key_pem
  email_address   = var.acme_email
}

resource "acme_certificate" "site" {
  count                     = local.use_le ? 1 : 0
  account_key_pem           = acme_registration.this[0].account_key_pem
  common_name               = var.domain_name
  subject_alternative_names = ["www.${var.domain_name}"]
  min_days_remaining        = 30 # any `terraform apply` in the last 30 days renews it
  recursive_nameservers     = [for ns in var.nameservers : "${ns}:53"]

  dns_challenge {
    provider = "oraclecloud"
    config = {
      OCI_TENANCY_OCID       = regex("tenancy=(\\S+)", local.oci_cfg)[0]
      OCI_USER_OCID          = regex("user=(\\S+)", local.oci_cfg)[0]
      OCI_PUBKEY_FINGERPRINT = regex("fingerprint=(\\S+)", local.oci_cfg)[0]
      OCI_PRIVKEY_FILE       = pathexpand(regex("key_file=(\\S+)", local.oci_cfg)[0])
      OCI_REGION             = var.region
      OCI_COMPARTMENT_OCID   = var.compartment_ocid
    }
  }
}

resource "tls_private_key" "self_signed" {
  count     = local.use_le || local.own_cert ? 0 : 1
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "self_signed" {
  count                 = local.use_le || local.own_cert ? 0 : 1
  private_key_pem       = tls_private_key.self_signed[0].private_key_pem
  validity_period_hours = 24 * 365
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
  subject {
    common_name = "three-tier.example"
  }
}

output "cert_pem" {
  value = (local.use_le ? "${acme_certificate.site[0].certificate_pem}${acme_certificate.site[0].issuer_pem}"
  : local.own_cert ? file(var.tls_cert_file) : tls_self_signed_cert.self_signed[0].cert_pem)
}
output "key_pem" {
  sensitive = true
  value = (local.use_le ? acme_certificate.site[0].private_key_pem
  : local.own_cert ? file(var.tls_key_file) : tls_private_key.self_signed[0].private_key_pem)
}
