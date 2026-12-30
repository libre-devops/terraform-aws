locals {
  region = lookup(var.regions, var.loc, "eu-west-2")
  name   = "rg-${var.short}-${var.loc}-${terraform.workspace}-001"
}

# A tag-based resource group, which costs nothing: it lists every resource tagged with its name.
module "rg" {
  source  = "libre-devops/resource-group/aws"
  version = "~> 6.0"

  resource_groups = {
    (local.name) = {}
  }
}
