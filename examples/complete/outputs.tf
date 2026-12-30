output "resource_group_arn" {
  description = "The ARN of the resource group."
  value       = aws_resourcegroups_group.this.arn
}

output "resource_group_name" {
  description = "The name of the resource group."
  value       = aws_resourcegroups_group.this.name
}

output "tags" {
  description = "The tags on the resource group."
  value       = aws_resourcegroups_group.this.tags
}
