variable "deployed_branch" {
  description = "Git branch the deployment came from. Filled in CI from TF_VAR_deployed_branch, which the action exports."
  type        = string
  default     = ""
}

variable "deployed_repo" {
  description = "Repository URL the deployment came from. Filled in CI from TF_VAR_deployed_repo, which the action exports."
  type        = string
  default     = ""
}

variable "loc" {
  description = "Outfix: short AWS region code used in resource names (for example euw2)."
  type        = string
  default     = "euw2"
}

variable "regions" {
  description = "Map of short region codes to AWS region names."
  type        = map(string)
  default = {
    euw1 = "eu-west-1"
    euw2 = "eu-west-2"
    eun1 = "eu-north-1"
    use1 = "us-east-1"
  }
}

variable "resource_types" {
  description = "Resource types the group lists, in CloudFormation form."
  type        = list(string)
  default     = ["AWS::S3::Bucket", "AWS::KMS::Key", "AWS::SecretsManager::Secret"]
}

variable "short" {
  description = "Infix: short product code used in resource names."
  type        = string
  default     = "ldo"
}
