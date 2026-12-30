# A good policy, which the policy action has to pass. One provider version, so that the check
# fetches one provider and a new release cannot change the result.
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
