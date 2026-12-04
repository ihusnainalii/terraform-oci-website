# VCN with a public subnet (load balancer) and private app + DB subnets, gateways,
# route tables, and one NSG per tier whose rules reference each other.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }

locals {
  subnets = {
    public = { cidr = "10.0.1.0/24", public = true }
    app    = { cidr = "10.0.2.0/24", public = false }
    db     = { cidr = "10.0.3.0/24", public = false }
  }
}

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

output "subnet_ids" { value = { for k, s in oci_core_subnet.this : k => s.id } }
output "subnet_cidrs" { value = { for k, s in local.subnets : k => s.cidr } }
output "nsg_ids" { value = local.nsg }
