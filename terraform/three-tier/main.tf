terraform {
  required_providers {
    oci  = { source = "oracle/oci", version = ">= 6.0" }
    tls  = { source = "hashicorp/tls", version = ">= 4.0" }
    acme = { source = "vancluever/acme", version = ">= 2.0" }
  }
}

# ---------- inputs ----------
variable "region" { type = string }
variable "compartment_ocid" { type = string } # from ../bootstrap output
variable "ssh_public_key" { type = string }   # contents of ~/.ssh/id_ed25519.pub
variable "admin_cidr" { type = string }       # admin public IP, e.g. "203.0.113.7/32" - only it may use the Bastion

variable "db_admin_password" {
  type      = string
  sensitive = true
  validation {
    condition     = length(var.db_admin_password) >= 8 && length(var.db_admin_password) <= 32 && can(regex("[A-Z]", var.db_admin_password)) && can(regex("[a-z]", var.db_admin_password)) && can(regex("[0-9]", var.db_admin_password)) && can(regex("[^A-Za-z0-9]", var.db_admin_password))
    error_message = "MySQL needs 8-32 chars with upper, lower, number and special character."
  }
}

variable "app_shape" {
  type    = string
  default = "VM.Standard.A1.Flex" # Always Free ARM. If "Out of host capacity": VM.Standard.E2.1.Micro (free, tiny) or VM.Standard.E4.Flex (paid)
}
variable "site_bucket" {
  type    = string
  default = "coming-soon-site" # bucket created by ../site; the app VMs serve its pages
}
variable "app_max_size" {
  type    = number
  default = 3 # A1: 3 x 1 OCPU fits the 4-OCPU free limit. E2.1.Micro: max 2 are free
}
variable "site_par_expires" {
  description = "When the app VMs' read access to the website bucket expires (RFC 3339). Move it forward and apply to extend."
  type        = string
  default     = "2030-01-01T00:00:00Z"
}

variable "delete_protection" {
  description = "Block deletion of the MySQL database. Set false and apply before terraform destroy."
  type        = bool
  default     = true
}

variable "lb_delete_protection" {
  description = "Block deletion of the load balancer. Off by default: it also blocks removing backends, so the instance pool leaves dead backends behind on scale-in or replacement."
  type        = bool
  default     = false
}

variable "db_shape" {
  type    = string
  default = "MySQL.Free" # Always Free MySQL HeatWave
}

# HTTPS certificate for the load balancer.
# Leave both empty -> a self-signed cert is generated (browser warning, fine for testing).
# For a real domain, point these at a CA-issued cert (e.g. Let's Encrypt fullchain.pem / privkey.pem).
variable "tls_cert_file" {
  type    = string
  default = ""
}
variable "tls_key_file" {
  type    = string
  default = ""
}

# ---------- Let's Encrypt (DNS-01 challenge through the OCI DNS zone) ----------
# Turn on only AFTER the registrar points the domain at the zone's nameservers.
variable "letsencrypt" {
  type    = bool
  default = false
}
variable "acme_email" {
  type    = string
  default = "" # expiry notices from Let's Encrypt
}
variable "acme_server_url" {
  type    = string
  default = "https://acme-v02.api.letsencrypt.org/directory" # staging: https://acme-staging-v02.api.letsencrypt.org/directory
}
variable "domain_name" {
  type    = string
  default = "" # e.g. "example.com"; empty = no DNS zone
}

provider "oci" {
  region              = var.region
  config_file_profile = "DEFAULT"
}

provider "acme" {
  server_url = var.acme_server_url
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_ocid
}

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.compartment_ocid
}

locals {
  ad = data.oci_identity_availability_domains.ads.availability_domains[0].name
}

# ---------- modules: one per tier/concern ----------
module "network" {
  source           = "../modules/network"
  compartment_ocid = var.compartment_ocid
}

module "dns" {
  source           = "../modules/dns"
  compartment_ocid = var.compartment_ocid
  domain_name      = var.domain_name
  lb_ip            = module.load_balancer.ip_address
}

module "certificate" {
  source           = "../modules/certificate"
  region           = var.region
  compartment_ocid = var.compartment_ocid
  domain_name      = var.domain_name
  letsencrypt      = var.letsencrypt
  acme_email       = var.acme_email
  nameservers      = module.dns.nameservers
  tls_cert_file    = var.tls_cert_file
  tls_key_file     = var.tls_key_file
}

module "load_balancer" {
  source            = "../modules/load-balancer"
  compartment_ocid  = var.compartment_ocid
  subnet_id         = module.network.subnet_ids["public"]
  nsg_id            = module.network.nsg_ids["lb"]
  cert_pem          = module.certificate.cert_pem
  key_pem           = module.certificate.key_pem
  delete_protection = var.lb_delete_protection
}

module "db_password" {
  source           = "../modules/vault-secret"
  compartment_ocid = var.compartment_ocid
  secret_name      = "three-tier-db-admin-password"
  description      = "MySQL admin password for the subscription API"
  value            = var.db_admin_password
}

module "database" {
  source              = "../modules/database"
  compartment_ocid    = var.compartment_ocid
  availability_domain = local.ad
  subnet_id           = module.network.subnet_ids["db"]
  nsg_id              = module.network.nsg_ids["db"]
  shape               = var.db_shape
  admin_password      = var.db_admin_password
  delete_protection   = var.delete_protection
}

module "app_tier" {
  source              = "../modules/app-tier"
  region              = var.region
  compartment_ocid    = var.compartment_ocid
  availability_domain = local.ad
  subnet_id           = module.network.subnet_ids["app"]
  nsg_id              = module.network.nsg_ids["app"]
  lb_subnet_cidr      = module.network.subnet_cidrs["public"]
  lb_id               = module.load_balancer.id
  backend_set_name    = module.load_balancer.backend_set_name
  shape               = var.app_shape
  max_size            = var.app_max_size
  ssh_public_key      = var.ssh_public_key
  db_host             = module.database.ip_address
  db_secret_id        = module.db_password.secret_id
  site_namespace      = data.oci_objectstorage_namespace.ns.namespace
  site_bucket         = var.site_bucket
  site_par_expires    = var.site_par_expires
}

# The app VMs' dynamic group (created in ../bootstrap), so the logging agent config targets them
data "oci_identity_compartment" "this" {
  id = var.compartment_ocid
}
data "oci_identity_dynamic_groups" "app" {
  compartment_id = data.oci_identity_compartment.this.compartment_id # the tenancy (root)
  name           = "three-tier-app-instances"
}

module "logging" {
  source           = "../modules/logging"
  compartment_ocid = var.compartment_ocid
  lb_id            = module.load_balancer.id
  dynamic_group_id = data.oci_identity_dynamic_groups.app.dynamic_groups[0].id
}

# SSH to the private VMs through managed sessions; no public IPs anywhere
resource "oci_bastion_bastion" "bastion" {
  compartment_id               = var.compartment_ocid
  name                         = "threetierbastion"
  bastion_type                 = "STANDARD"
  target_subnet_id             = module.network.subnet_ids["app"]
  client_cidr_block_allow_list = [var.admin_cidr]
}

# ---------- outputs ----------
output "app_url" {
  value = var.domain_name == "" ? "https://${module.load_balancer.ip_address}" : "https://${var.domain_name}"
}
output "lb_ip" { value = module.load_balancer.ip_address }
output "db_private_ip" { value = module.database.ip_address }
output "db_secret_id" { value = module.db_password.secret_id }
output "bastion_id" { value = oci_bastion_bastion.bastion.id }
output "nameservers" {
  description = "Set these as NS1-NS4 at the domain registrar"
  value       = module.dns.nameservers
}
