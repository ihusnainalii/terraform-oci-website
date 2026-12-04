# Public flexible load balancer (Always Free 10 Mbps): HTTPS listener with the given certificate,
# port 80 that only redirects to 443, and a backend set the app instance pool registers into.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }
variable "subnet_id" { type = string }
variable "nsg_id" { type = string }
variable "cert_pem" { type = string }
variable "key_pem" {
  type      = string
  sensitive = true
}
variable "delete_protection" { type = bool }

resource "oci_load_balancer_load_balancer" "lb" {
  compartment_id               = var.compartment_ocid
  display_name                 = "three-tier-lb"
  shape                        = "flexible"
  subnet_ids                   = [var.subnet_id]
  network_security_group_ids   = [var.nsg_id]
  is_delete_protection_enabled = var.delete_protection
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

resource "oci_load_balancer_certificate" "site" {
  load_balancer_id   = oci_load_balancer_load_balancer.lb.id
  certificate_name   = "site-${substr(sha1(var.cert_pem), 0, 8)}" # LB certs are immutable: new cert = new name
  public_certificate = var.cert_pem
  private_key        = var.key_pem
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

output "id" { value = oci_load_balancer_load_balancer.lb.id }
output "backend_set_name" { value = oci_load_balancer_backend_set.app.name }
output "ip_address" { value = oci_load_balancer_load_balancer.lb.ip_address_details[0].ip_address }
