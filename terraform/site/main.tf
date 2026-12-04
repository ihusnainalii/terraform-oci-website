# The coming-soon pages (../../website) in a private Object Storage bucket.
terraform {
  required_providers {
    oci = { source = "oracle/oci", version = ">= 6.0" }
  }
}

variable "region" { type = string }           # e.g. "eu-frankfurt-1", "uk-london-1"
variable "compartment_ocid" { type = string } # from ../bootstrap output
variable "bucket_name" {
  type    = string
  default = "coming-soon-site"
}

# Auth comes from ~/.oci/config (DEFAULT profile) - see README.
provider "oci" {
  region              = var.region
  config_file_profile = "DEFAULT"
}

module "static_site" {
  source           = "../modules/static-site"
  compartment_ocid = var.compartment_ocid
  bucket_name      = var.bucket_name
  site_dir         = "${path.module}/../../website"
}

moved {
  from = oci_objectstorage_bucket.site
  to   = module.static_site.oci_objectstorage_bucket.site
}
moved {
  from = oci_objectstorage_object.site
  to   = module.static_site.oci_objectstorage_object.site
}

output "bucket" {
  description = "Private bucket; the 3-tier app VMs serve its pages"
  value       = module.static_site.bucket
}
