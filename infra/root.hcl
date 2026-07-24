# Root Terragrunt config for the orders team.
#
# Identical shape to inventory's root.hcl -- only the team identity, cost center,
# and state key prefix differ. That symmetry is the point: two independent teams,
# the same paved-road conventions.

locals {
  team   = "orders"
  region = "us-west-2"

  # DEMO SHORTCUT: same account as inventory for the demo; in a real landing zone
  # this is a separate account. Only this id and the OIDC role ARN would change.
  # State is isolated by the per-team S3 key prefix below. See
  # platform/docs/adr/0003 and the landing zone standard:
  # platform/docs/landing-zone-standards.md (platform/docs/adr/0004).
  aws_account_id = get_env("AWS_ACCOUNT_ID", "000000000000")

  cost_center = "cc-orders"
  project     = "migration-examples"

  state_bucket = "migration-examples-tfstate-${local.aws_account_id}"
}

remote_state {
  backend = "s3"
  generate = {
    path      = "backend.tf"
    if_exists = "overwrite_terragrunt"
  }
  config = {
    bucket       = local.state_bucket
    key          = "${local.team}/${path_relative_to_include()}/terraform.tfstate"
    region       = local.region
    encrypt      = true
    use_lockfile = true
  }
}

generate "provider" {
  path      = "provider.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<-EOF
    provider "aws" {
      region              = "${local.region}"
      allowed_account_ids = ["${local.aws_account_id}"]

      default_tags {
        tags = {
          Project     = "${local.project}"
          Team        = "${local.team}"
          CostCenter  = "${local.cost_center}"
          Environment = "dev"
          ManagedBy   = "terragrunt"
        }
      }
    }
  EOF
}

inputs = {
  team        = local.team
  region      = local.region
  environment = "dev"
}
