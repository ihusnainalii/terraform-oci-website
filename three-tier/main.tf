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
  default = "coming-soon-site" # bucket created by the root folder; the app VMs serve its pages
}
data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.compartment_ocid
}
variable "app_max_size" {
  type    = number
  default = 3 # A1: 3 x 1 OCPU fits the 4-OCPU free limit. E2.1.Micro: max 2 are free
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

provider "oci" {
  region              = var.region
  config_file_profile = "DEFAULT"
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_ocid
}

locals {
  ad = data.oci_identity_availability_domains.ads.availability_domains[0].name
}

# ---------- network (VPC equivalent) ----------
resource "oci_core_vcn" "main" {
  compartment_id = var.compartment_ocid
  cidr_blocks    = ["10.0.0.0/16"]
  display_name   = "three-tier-vcn"
  dns_label      = "threetier"
}

resource "oci_core_internet_gateway" "igw" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
}

resource "oci_core_nat_gateway" "nat" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
}

data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

resource "oci_core_service_gateway" "sgw" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  services { service_id = data.oci_core_services.all.services[0].id }
}

resource "oci_core_route_table" "public" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "public-rt"
  route_rules {
    destination       = "0.0.0.0/0"
    network_entity_id = oci_core_internet_gateway.igw.id
  }
}

resource "oci_core_route_table" "private" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "private-rt"
  route_rules {
    destination       = "0.0.0.0/0"
    network_entity_id = oci_core_nat_gateway.nat.id
  }
  route_rules {
    destination       = data.oci_core_services.all.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.sgw.id
  }
}

# The VCN's default security list allows SSH from anywhere; strip it so NSGs alone decide ingress.
resource "oci_core_default_security_list" "default" {
  manage_default_resource_id = oci_core_vcn.main.default_security_list_id
  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
  }
  ingress_security_rules { # path-MTU discovery, keep it
    source   = "0.0.0.0/0"
    protocol = "1"
    icmp_options {
      type = 3
      code = 4
    }
  }
}

locals {
  subnets = {
    public = { cidr = "10.0.1.0/24", public = true }
    app    = { cidr = "10.0.2.0/24", public = false }
    db     = { cidr = "10.0.3.0/24", public = false }
  }
}

resource "oci_core_subnet" "this" {
  for_each                   = local.subnets
  compartment_id             = var.compartment_ocid
  vcn_id                     = oci_core_vcn.main.id
  cidr_block                 = each.value.cidr
  display_name               = "${each.key}-subnet"
  dns_label                  = each.key
  prohibit_public_ip_on_vnic = !each.value.public
  route_table_id             = each.value.public ? oci_core_route_table.public.id : oci_core_route_table.private.id
  security_list_ids          = [oci_core_vcn.main.default_security_list_id]
}

# ---------- firewalls (Security Group equivalent) ----------
resource "oci_core_network_security_group" "this" {
  for_each       = toset(["lb", "app", "db"])
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${each.key}-nsg"
}

locals {
  nsg = { for k, v in oci_core_network_security_group.this : k => v.id }
  ingress = {
    lb_http   = { nsg = "lb", port = 80, source = "0.0.0.0/0", type = "CIDR_BLOCK" } # only redirects to 443
    lb_https  = { nsg = "lb", port = 443, source = "0.0.0.0/0", type = "CIDR_BLOCK" }
    app_http  = { nsg = "app", port = 80, source = local.nsg.lb, type = "NETWORK_SECURITY_GROUP" }
    app_ssh   = { nsg = "app", port = 22, source = local.subnets.app.cidr, type = "CIDR_BLOCK" } # Bastion lives in the app subnet
    db_mysql  = { nsg = "db", port = 3306, source = local.nsg.app, type = "NETWORK_SECURITY_GROUP" }
    db_mysqlx = { nsg = "db", port = 33060, source = local.nsg.app, type = "NETWORK_SECURITY_GROUP" }
  }
}

resource "oci_core_network_security_group_security_rule" "ingress" {
  for_each                  = local.ingress
  network_security_group_id = local.nsg[each.value.nsg]
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = each.value.source
  source_type               = each.value.type
  tcp_options {
    destination_port_range {
      min = each.value.port
      max = each.value.port
    }
  }
}

resource "oci_core_network_security_group_security_rule" "egress" {
  for_each                  = local.nsg
  network_security_group_id = each.value
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
}

# ---------- web tier: load balancer (ALB equivalent) ----------
resource "oci_load_balancer_load_balancer" "lb" {
  compartment_id             = var.compartment_ocid
  display_name               = "three-tier-lb"
  shape                      = "flexible"
  subnet_ids                 = [oci_core_subnet.this["public"].id]
  network_security_group_ids = [local.nsg.lb]
  shape_details {
    minimum_bandwidth_in_mbps = 10 # 10 Mbps = Always Free
    maximum_bandwidth_in_mbps = 10
  }
}

resource "oci_load_balancer_backend_set" "app" {
  load_balancer_id = oci_load_balancer_load_balancer.lb.id
  name             = "app"
  policy           = "ROUND_ROBIN"
  health_checker {
    protocol = "HTTP"
    port     = 80
    url_path = "/healthz"
  }
}

# ---------- HTTPS ----------
# ---------- Let's Encrypt (DNS-01 challenge through the OCI DNS zone) ----------
# Turn on only AFTER the registrar points the domain at the zone's nameservers:
# Let's Encrypt checks the challenge TXT record over public DNS.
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

provider "acme" {
  server_url = var.acme_server_url
}

locals {
  use_le   = var.letsencrypt && var.domain_name != ""
  own_cert = !local.use_le && var.tls_cert_file != ""
  # ponytail: reads the DEFAULT profile of ~/.oci/config; switch to explicit variables if you use several profiles
  oci_cfg = file(pathexpand("~/.oci/config"))
}

resource "tls_private_key" "acme_account" {
  count     = local.use_le ? 1 : 0
  algorithm = "ECDSA"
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
  # ask the zone's own OCI nameservers, so public resolver caches can't delay the check
  recursive_nameservers = [for ns in oci_dns_zone.site[0].nameservers : "${trimsuffix(ns.hostname, ".")}:53"]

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

  depends_on = [oci_dns_zone.site]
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

locals {
  # Let's Encrypt > supplied files > self-signed
  cert_pem = (local.use_le ? "${acme_certificate.site[0].certificate_pem}${acme_certificate.site[0].issuer_pem}"
  : local.own_cert ? file(var.tls_cert_file) : tls_self_signed_cert.self_signed[0].cert_pem)
  key_pem = (local.use_le ? acme_certificate.site[0].private_key_pem
  : local.own_cert ? file(var.tls_key_file) : tls_private_key.self_signed[0].private_key_pem)
}

resource "oci_load_balancer_certificate" "site" {
  load_balancer_id   = oci_load_balancer_load_balancer.lb.id
  certificate_name   = "site-${substr(sha1(local.cert_pem), 0, 8)}" # LB certs are immutable: new cert = new name
  public_certificate = local.cert_pem
  private_key        = local.key_pem
  lifecycle {
    create_before_destroy = true
  }
}

resource "oci_load_balancer_listener" "https" {
  load_balancer_id         = oci_load_balancer_load_balancer.lb.id
  name                     = "https"
  default_backend_set_name = oci_load_balancer_backend_set.app.name
  port                     = 443
  protocol                 = "HTTP"
  ssl_configuration {
    certificate_name        = oci_load_balancer_certificate.site.certificate_name
    verify_peer_certificate = false
  }
}

# Port 80 exists only to send everyone to HTTPS.
resource "oci_load_balancer_rule_set" "to_https" {
  load_balancer_id = oci_load_balancer_load_balancer.lb.id
  name             = "to_https"
  items {
    action        = "REDIRECT"
    response_code = 301
    conditions {
      attribute_name  = "PATH"
      attribute_value = "/"
      operator        = "PREFIX_MATCH"
    }
    redirect_uri {
      protocol = "HTTPS"
      port     = 443
      host     = "{host}"
      path     = "{path}"
      query    = "{query}"
    }
  }
}

resource "oci_load_balancer_listener" "http" {
  load_balancer_id         = oci_load_balancer_load_balancer.lb.id
  name                     = "http"
  default_backend_set_name = oci_load_balancer_backend_set.app.name
  port                     = 80
  protocol                 = "HTTP"
  rule_set_names           = [oci_load_balancer_rule_set.to_https.name]
}

# ---------- app tier: auto-scaled VMs (Launch Template + ASG equivalent) ----------
data "oci_core_images" "ol9" {
  compartment_id           = var.compartment_ocid
  operating_system         = "Oracle Linux"
  operating_system_version = "9"
  shape                    = var.app_shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

resource "oci_core_instance_configuration" "app" {
  compartment_id = var.compartment_ocid
  display_name   = "app-config"
  instance_details {
    instance_type = "compute"
    launch_details {
      compartment_id = var.compartment_ocid
      shape          = var.app_shape
      dynamic "shape_config" { # only Flex shapes take a size; fixed shapes (E2.1.Micro) don't
        for_each = strcontains(var.app_shape, "Flex") ? [1] : []
        content {
          ocpus         = 1
          memory_in_gbs = 6
        }
      }
      create_vnic_details {
        assign_public_ip = false
        nsg_ids          = [local.nsg.app]
      }
      source_details {
        source_type = "image"
        image_id    = data.oci_core_images.ol9.images[0].id
      }
      metadata = {
        ssh_authorized_keys = var.ssh_public_key
        user_data = base64encode(templatefile("${path.module}/cloud-init.sh.tftpl", {
          app_py         = file("${path.module}/app/subscribe.py")
          db_host        = oci_mysql_mysql_db_system.db.ip_address
          db_password    = var.db_admin_password
          lb_subnet_cidr = local.subnets.public.cidr
          site_url       = "https://objectstorage.${var.region}.oraclecloud.com/n/${data.oci_objectstorage_namespace.ns.namespace}/b/${var.site_bucket}/o"
        }))
      }
      agent_config {
        plugins_config {
          name          = "Bastion"
          desired_state = "ENABLED"
        }
      }
    }
  }
}

resource "oci_core_instance_pool" "app" {
  compartment_id            = var.compartment_ocid
  display_name              = "app-pool"
  instance_configuration_id = oci_core_instance_configuration.app.id
  size                      = 2
  placement_configurations {
    availability_domain = local.ad
    primary_subnet_id   = oci_core_subnet.this["app"].id
    fault_domains       = ["FAULT-DOMAIN-1", "FAULT-DOMAIN-2", "FAULT-DOMAIN-3"]
  }
  load_balancers {
    load_balancer_id = oci_load_balancer_load_balancer.lb.id
    backend_set_name = oci_load_balancer_backend_set.app.name
    port             = 80
    vnic_selection   = "PrimaryVnic"
  }
  lifecycle {
    ignore_changes = [size] # autoscaling owns the size after creation
  }
}

resource "oci_autoscaling_auto_scaling_configuration" "app" {
  compartment_id       = var.compartment_ocid
  display_name         = "app-autoscaling"
  cool_down_in_seconds = 300
  auto_scaling_resources {
    id   = oci_core_instance_pool.app.id
    type = "instancePool"
  }
  policies {
    policy_type  = "threshold"
    display_name = "cpu"
    capacity {
      initial = 2
      min     = 2
      max     = var.app_max_size
    }
    rules {
      display_name = "scale-out"
      action {
        type  = "CHANGE_COUNT_BY"
        value = 1
      }
      metric {
        metric_type = "CPU_UTILIZATION"
        threshold {
          operator = "GT"
          value    = 70
        }
      }
    }
    rules {
      display_name = "scale-in"
      action {
        type  = "CHANGE_COUNT_BY"
        value = -1
      }
      metric {
        metric_type = "CPU_UTILIZATION"
        threshold {
          operator = "LT"
          value    = 20
        }
      }
    }
  }
}

# ---------- data tier: managed MySQL (RDS equivalent) ----------
resource "oci_mysql_mysql_db_system" "db" {
  compartment_id          = var.compartment_ocid
  display_name            = "three-tier-db"
  availability_domain     = local.ad
  subnet_id               = oci_core_subnet.this["db"].id
  nsg_ids                 = [local.nsg.db]
  shape_name              = var.db_shape
  data_storage_size_in_gb = 50
  admin_username          = "admin"
  admin_password          = var.db_admin_password
}

# ---------- SSH access to private VMs (no public IPs anywhere) ----------
resource "oci_bastion_bastion" "bastion" {
  compartment_id               = var.compartment_ocid
  name                         = "threetierbastion"
  bastion_type                 = "STANDARD"
  target_subnet_id             = oci_core_subnet.this["app"].id
  client_cidr_block_allow_list = [var.admin_cidr]
}

# ---------- outputs ----------
output "app_url" {
  value = "https://${oci_load_balancer_load_balancer.lb.ip_address_details[0].ip_address}"
}
output "db_private_ip" {
  value = oci_mysql_mysql_db_system.db.ip_address
}
output "bastion_id" {
  value = oci_bastion_bastion.bastion.id
}

# ---------- DNS (optional): set domain_name to host the zone in OCI ----------
variable "domain_name" {
  type    = string
  default = "" # e.g. "example.com"; empty = no DNS zone
}

resource "oci_dns_zone" "site" {
  count          = var.domain_name == "" ? 0 : 1
  compartment_id = var.compartment_ocid
  name           = var.domain_name
  zone_type      = "PRIMARY"
}

# apex + www -> load balancer
resource "oci_dns_rrset" "a" {
  for_each        = var.domain_name == "" ? toset([]) : toset([var.domain_name, "www.${var.domain_name}"])
  zone_name_or_id = oci_dns_zone.site[0].id
  compartment_id  = var.compartment_ocid
  domain          = each.value
  rtype           = "A"
  items {
    domain = each.value
    rtype  = "A"
    rdata  = oci_load_balancer_load_balancer.lb.ip_address_details[0].ip_address
    ttl    = 300
  }
}

output "nameservers" {
  description = "Set these as NS1-NS4 at the domain registrar"
  value       = var.domain_name == "" ? [] : oci_dns_zone.site[0].nameservers[*].hostname
}
