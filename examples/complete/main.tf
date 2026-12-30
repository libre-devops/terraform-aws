locals {
  region = lookup(var.regions, var.loc, "eu-west-2")
  name   = "rg-${var.short}-${var.loc}-${terraform.workspace}-002"

  # DeployedBranch and DeployedRepo are left out when empty, as they are outside CI.
  tags = { for k, v in {
    Environment    = title(terraform.workspace)
    ManagedBy      = "Terraform"
    DeployedBranch = var.deployed_branch
    DeployedRepo   = var.deployed_repo
  } : k => v if v != "" }
}

# A tag-based resource group, which costs nothing. It lists the buckets, keys and secrets tagged
# with its name, and carries the git context the action exports. AWS takes only letters, digits,
# spaces, underscores, dots and hyphens in a group's description.
resource "aws_resourcegroups_group" "this" {
  name        = local.name
  description = "Resources of ${var.short} in ${terraform.workspace} by the ResourceGroup tag."

  resource_query {
    type = "TAG_FILTERS_1_0"
    query = jsonencode({
      ResourceTypeFilters = var.resource_types
      TagFilters          = [{ Key = "ResourceGroup", Values = [local.name] }]
    })
  }

  tags = local.tags
}
