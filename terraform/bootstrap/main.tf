# Run ONCE as a tenancy admin. Creates the compartments, a least-privilege group + policy,
# and a budget alert per compartment. The other folders then run as a user in that group.

terraform {
  required_providers {
    oci = { source = "oracle/oci", version = ">= 6.0" }
  }
}

variable "tenancy_ocid" { type = string }
variable "home_region" { type = string } # IAM changes only work in the tenancy HOME region (Console > Tenancy details)
variable "alert_email" { type = string }

variable "compartments" {
  type    = set(string)
  default = ["coming-soon", "three-tier"]
}
variable "deployer_user_ocids" {
  type    = list(string)
  default = [] # existing users to put in the deployer group (e.g. a dedicated "terraform" user)
}
variable "monthly_budget_usd" {
  type    = number
  default = 1 # alert as soon as anything stops being Always Free
}

provider "oci" {
  region              = var.home_region
  config_file_profile = "DEFAULT"
}

resource "oci_identity_compartment" "this" {
  for_each       = var.compartments
  compartment_id = var.tenancy_ocid
  name           = each.value
  description    = "Managed by Terraform (bootstrap)"
  enable_delete  = true # lets `terraform destroy` remove it (only once it's empty)
}

resource "oci_identity_group" "deployers" {
  compartment_id = var.tenancy_ocid
  name           = "terraform-deployers"
  description    = "Can manage everything inside the project compartments, nothing else"
}

resource "oci_identity_user_group_membership" "deployers" {
  for_each = toset(var.deployer_user_ocids)
  group_id = oci_identity_group.deployers.id
  user_id  = each.value
}

# Every VM in the three-tier compartment, so the app VMs can authenticate as themselves (instance principal)
resource "oci_identity_dynamic_group" "app" {
  compartment_id = var.tenancy_ocid
  name           = "three-tier-app-instances"
  description    = "App VMs in the three-tier compartment"
  matching_rule  = "ALL {instance.compartment.id = '${oci_identity_compartment.this["three-tier"].id}'}"
}

# Policies on compartments must live in the parent (here: the tenancy root).
resource "oci_identity_policy" "deployers" {
  compartment_id = var.tenancy_ocid
  name           = "terraform-deployers"
  description    = "Least privilege for Terraform deployers"
  statements = flatten([
    for c in oci_identity_compartment.this : [
      "Allow group ${oci_identity_group.deployers.name} to manage all-resources in compartment ${c.name}",
      # MySQL HeatWave DB systems attached to an NSG act as themselves (resource principal) to join the NSG and create their VNIC
      "Allow any-user to {NETWORK_SECURITY_GROUP_UPDATE_MEMBERS} in compartment ${c.name} where all {request.principal.type='mysqldbsystem', request.resource.compartment.id='${c.id}'}",
      "Allow any-user to {VNIC_CREATE, VNIC_UPDATE, VNIC_ASSOCIATE_NETWORK_SECURITY_GROUP, VNIC_DISASSOCIATE_NETWORK_SECURITY_GROUP} in compartment ${c.name} where all {request.principal.type='mysqldbsystem', request.resource.compartment.id='${c.id}'}",
    ]
  ])
}

# The app VMs may read secret contents (only) in their own compartment: the DB password in OCI Vault
resource "oci_identity_policy" "app_secrets" {
  compartment_id = var.tenancy_ocid
  name           = "three-tier-app-secrets"
  description    = "App VMs read the DB password from OCI Vault and push their logs to OCI Logging"
  statements = [
    "Allow dynamic-group ${oci_identity_dynamic_group.app.name} to read secret-bundles in compartment ${oci_identity_compartment.this["three-tier"].name}",
    "Allow dynamic-group ${oci_identity_dynamic_group.app.name} to use log-content in compartment ${oci_identity_compartment.this["three-tier"].name}",
  ]
}

resource "oci_budget_budget" "this" {
  for_each       = oci_identity_compartment.this
  compartment_id = var.tenancy_ocid
  display_name   = "${each.key}-budget"
  amount         = var.monthly_budget_usd
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [each.value.id]
}

resource "oci_budget_alert_rule" "this" {
  for_each       = oci_budget_budget.this
  budget_id      = each.value.id
  display_name   = "over-budget"
  type           = "ACTUAL"
  threshold      = 100
  threshold_type = "PERCENTAGE"
  recipients     = var.alert_email
  message        = "OCI spend in ${each.key} reached its budget."
}

output "compartment_ocids" {
  description = "Paste into compartment_ocid in ../terraform.tfvars and ../three-tier/terraform.tfvars"
  value       = { for k, c in oci_identity_compartment.this : k => c.id }
}
