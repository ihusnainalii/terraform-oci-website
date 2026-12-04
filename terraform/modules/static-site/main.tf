# A private bucket holding every *.html and *.css file of site_dir.
terraform {
  required_providers {
    oci = { source = "oracle/oci" }
  }
}

variable "compartment_ocid" { type = string }
variable "bucket_name" { type = string }
variable "site_dir" { type = string }

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.compartment_ocid
}

resource "oci_objectstorage_bucket" "site" {
  compartment_id = var.compartment_ocid
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = var.bucket_name
  access_type    = "NoPublicAccess" # private: the app VMs read it through a pre-authenticated request
}

locals {
  files = fileset(var.site_dir, "{*.html,*.css}") # add a page = add a file
  mime  = { html = "text/html", css = "text/css" }
}

resource "oci_objectstorage_object" "site" {
  for_each     = local.files
  namespace    = data.oci_objectstorage_namespace.ns.namespace
  bucket       = oci_objectstorage_bucket.site.name
  object       = each.value
  content      = file("${var.site_dir}/${each.value}")
  content_type = local.mime[regex("[^.]+$", each.value)]
}

output "namespace" { value = data.oci_objectstorage_namespace.ns.namespace }
output "bucket" { value = oci_objectstorage_bucket.site.name }
