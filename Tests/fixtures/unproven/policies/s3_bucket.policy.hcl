# tfpolicy test passes this folder. The policy action fails it, because no test breaks the policy.
policy {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
  }
}

resource_policy "aws_s3_bucket_public_access_block" "block_public_policy" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.block_public_policy == true
    error_message = "Set block_public_policy to true, so that the bucket refuses a policy that makes it public."
  }
}
