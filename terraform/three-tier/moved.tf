# State addresses from before the split into modules (Dec 2026). Safe to delete once every copy of the state has been applied.
moved {
  from = oci_core_vcn.main
  to   = module.network.oci_core_vcn.main
}
moved {
  from = oci_core_internet_gateway.igw
  to   = module.network.oci_core_internet_gateway.igw
}
moved {
  from = oci_core_nat_gateway.nat
  to   = module.network.oci_core_nat_gateway.nat
}
moved {
  from = oci_core_service_gateway.sgw
  to   = module.network.oci_core_service_gateway.sgw
}
moved {
  from = oci_core_route_table.public
  to   = module.network.oci_core_route_table.public
}
moved {
  from = oci_core_route_table.private
  to   = module.network.oci_core_route_table.private
}
moved {
  from = oci_core_default_security_list.default
  to   = module.network.oci_core_default_security_list.default
}
moved {
  from = oci_core_subnet.this
  to   = module.network.oci_core_subnet.this
}
moved {
  from = oci_core_network_security_group.this
  to   = module.network.oci_core_network_security_group.this
}
moved {
  from = oci_core_network_security_group_security_rule.ingress
  to   = module.network.oci_core_network_security_group_security_rule.ingress
}
moved {
  from = oci_core_network_security_group_security_rule.egress
  to   = module.network.oci_core_network_security_group_security_rule.egress
}
moved {
  from = oci_load_balancer_load_balancer.lb
  to   = module.load_balancer.oci_load_balancer_load_balancer.lb
}
moved {
  from = oci_load_balancer_backend_set.app
  to   = module.load_balancer.oci_load_balancer_backend_set.app
}
moved {
  from = oci_load_balancer_certificate.site
  to   = module.load_balancer.oci_load_balancer_certificate.site
}
moved {
  from = oci_load_balancer_listener.https
  to   = module.load_balancer.oci_load_balancer_listener.https
}
moved {
  from = oci_load_balancer_rule_set.to_https
  to   = module.load_balancer.oci_load_balancer_rule_set.to_https
}
moved {
  from = oci_load_balancer_listener.http
  to   = module.load_balancer.oci_load_balancer_listener.http
}
moved {
  from = tls_private_key.acme_account
  to   = module.certificate.tls_private_key.acme_account
}
moved {
  from = acme_registration.this
  to   = module.certificate.acme_registration.this
}
moved {
  from = acme_certificate.site
  to   = module.certificate.acme_certificate.site
}
moved {
  from = tls_private_key.self_signed
  to   = module.certificate.tls_private_key.self_signed
}
moved {
  from = tls_self_signed_cert.self_signed
  to   = module.certificate.tls_self_signed_cert.self_signed
}
moved {
  from = oci_dns_zone.site
  to   = module.dns.oci_dns_zone.site
}
moved {
  from = oci_dns_rrset.a
  to   = module.dns.oci_dns_rrset.a
}
moved {
  from = oci_kms_vault.app
  to   = module.db_password.oci_kms_vault.app
}
moved {
  from = oci_kms_key.secrets
  to   = module.db_password.oci_kms_key.secrets
}
moved {
  from = oci_vault_secret.db_password
  to   = module.db_password.oci_vault_secret.db_password
}
moved {
  from = oci_mysql_mysql_db_system.db
  to   = module.database.oci_mysql_mysql_db_system.db
}
moved {
  from = oci_objectstorage_preauthrequest.site
  to   = module.app_tier.oci_objectstorage_preauthrequest.site
}
moved {
  from = oci_core_instance_configuration.app
  to   = module.app_tier.oci_core_instance_configuration.app
}
moved {
  from = oci_core_instance_pool.app
  to   = module.app_tier.oci_core_instance_pool.app
}
moved {
  from = oci_autoscaling_auto_scaling_configuration.app
  to   = module.app_tier.oci_autoscaling_auto_scaling_configuration.app
}
