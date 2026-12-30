terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0, < 7.0.0"
    }
  }

  # The bucket, its region and the state key come from the init args, which the action builds.
  backend "s3" {
    use_lockfile = true
  }
}
