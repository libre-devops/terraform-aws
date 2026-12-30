policytest {
  targets = ["s3_bucket.policy.hcl"]
}

resource "aws_s3_bucket_public_access_block" "public_policy_blocked" {
  attrs = {
    block_public_policy = true
  }
}

resource "aws_s3_bucket_public_access_block" "public_policy_allowed" {
  expect_failure = true
  attrs = {
    block_public_policy = false
  }
}
