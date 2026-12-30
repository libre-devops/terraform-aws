output "resource_group_arn" {
  description = "The ARN of the resource group."
  value       = module.rg.arns[local.name]
}

output "resource_group_name" {
  description = "The name of the resource group."
  value       = module.rg.names[local.name]
}

output "tags" {
  description = "The tags on the resource group."
  value       = module.rg.resource_groups[local.name].tags
}
