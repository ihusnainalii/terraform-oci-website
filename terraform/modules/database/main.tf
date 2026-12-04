# Managed MySQL HeatWave in the private DB subnet, reachable only from the app NSG.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }
variable "availability_domain" { type = string }
variable "subnet_id" { type = string }
variable "nsg_id" { type = string }
variable "shape" { type = string }
variable "admin_password" {
  type      = string
  sensitive = true
}
variable "delete_protection" { type = bool }

resource "oci_mysql_mysql_db_system" "db" {
  compartment_id          = var.compartment_ocid
  display_name            = "three-tier-db"
  availability_domain     = var.availability_domain
  subnet_id               = var.subnet_id
  nsg_ids                 = [var.nsg_id]
  shape_name              = var.shape
  data_storage_size_in_gb = 50
  admin_username          = "admin"
  admin_password          = var.admin_password
  deletion_policy {
    is_delete_protected = var.delete_protection
  }
}

output "ip_address" { value = oci_mysql_mysql_db_system.db.ip_address }
