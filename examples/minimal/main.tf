locals {
  region = lookup(var.regions, var.loc, "eu-west-2")
  name   = "rg-${var.short}-${var.loc}-${terraform.workspace}-001"
}

# A tag-based resource group, which costs nothing: it lists every resource tagged with its name.
resource "aws_resourcegroups_group" "this" {
  name = local.name

  resource_query {
    query = jsonencode({
      ResourceTypeFilters = ["AWS::AllSupported"]
      TagFilters          = [{ Key = "ResourceGroup", Values = [local.name] }]
    })
  }
}
