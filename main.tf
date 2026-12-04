terraform {
  required_providers {
    oci = { source = "oracle/oci", version = ">= 6.0" }
  }
}

variable "region" { type = string }           # e.g. "eu-frankfurt-1", "uk-london-1"
variable "compartment_ocid" { type = string } # from bootstrap/ output
variable "bucket_name" {
  type    = string
  default = "coming-soon-site"
}

# Auth comes from ~/.oci/config (DEFAULT profile) - see README.
provider "oci" {
  region              = var.region
  config_file_profile = "DEFAULT"
}

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.compartment_ocid
}

resource "oci_objectstorage_bucket" "site" {
  compartment_id = var.compartment_ocid
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = var.bucket_name
  access_type    = "ObjectReadWithoutList" # anyone can GET a file by name; nobody can list the bucket
}

# Every page + the stylesheet. Add a new .html file and it's uploaded on the next apply.
locals {
  site_files = fileset(path.module, "{*.html,*.css}")
  mime       = { html = "text/html", css = "text/css" }
}

resource "oci_objectstorage_object" "site" {
  for_each     = local.site_files
  namespace    = data.oci_objectstorage_namespace.ns.namespace
  bucket       = oci_objectstorage_bucket.site.name
  object       = each.value
  content      = file("${path.module}/${each.value}")
  content_type = local.mime[regex("[^.]+$", each.value)]
}

output "url" {
  value = "https://objectstorage.${var.region}.oraclecloud.com/n/${data.oci_objectstorage_namespace.ns.namespace}/b/${oci_objectstorage_bucket.site.name}/o/index.html"
}
