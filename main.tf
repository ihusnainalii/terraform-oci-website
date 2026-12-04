terraform {
  required_providers {
    oci = { source = "oracle/oci", version = ">= 6.0" }
  }
}

variable "region" { type = string }           # e.g. "me-dubai-1", "uk-london-1"
variable "compartment_ocid" { type = string } # root compartment = your tenancy OCID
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
  access_type    = "ObjectRead" # anyone can GET objects; listing stays private
}

resource "oci_objectstorage_object" "index" {
  namespace    = data.oci_objectstorage_namespace.ns.namespace
  bucket       = oci_objectstorage_bucket.site.name
  object       = "index.html"
  content      = file("${path.module}/index.html")
  content_type = "text/html"
}

output "url" {
  value = "https://objectstorage.${var.region}.oraclecloud.com/n/${data.oci_objectstorage_namespace.ns.namespace}/b/${oci_objectstorage_bucket.site.name}/o/index.html"
}
