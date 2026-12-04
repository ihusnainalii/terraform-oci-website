# One secret in OCI Vault: a DEFAULT (shared-HSM, Always Free) vault, an HSM key, and the secret.
# Readers authenticate as themselves (instance principal) - see the dynamic group in bootstrap/.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }
variable "secret_name" { type = string }
variable "description" { type = string }
variable "value" {
  type      = string
  sensitive = true
}

resource "oci_kms_vault" "app" {
  compartment_id = var.compartment_ocid
  display_name   = "three-tier-vault"
  vault_type     = "DEFAULT" # a VIRTUAL_PRIVATE vault is paid
}

resource "oci_kms_key" "secrets" {
  compartment_id      = var.compartment_ocid
  display_name        = "three-tier-secrets"
  management_endpoint = oci_kms_vault.app.management_endpoint
  protection_mode     = "HSM" # first 20 HSM key versions are Always Free
  key_shape {
    algorithm = "AES"
    length    = 32
  }
}

resource "oci_vault_secret" "db_password" {
  compartment_id = var.compartment_ocid
  vault_id       = oci_kms_vault.app.id
  key_id         = oci_kms_key.secrets.id
  secret_name    = var.secret_name
  description    = var.description
  secret_content {
    content_type = "BASE64"
    content      = base64encode(var.value)
  }
}

output "secret_id" { value = oci_vault_secret.db_password.id }
