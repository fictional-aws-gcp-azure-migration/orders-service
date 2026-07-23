include "root" {
  path = find_in_parent_folders("root.hcl")
}

terraform {
  source = "${get_repo_root()}/infra/modules/service"
}

# Within-team dependency: the service needs the network's outputs. This is a
# legitimate `dependency` block -- same team, same repo, same state ownership.
# (The CROSS-team dependency on inventory is deliberately NOT a dependency block;
# it goes through SSM. See platform/docs/adr/0002.)
dependency "network" {
  config_path = "../network"

  # mock_outputs let `terragrunt run --all -- plan` succeed on a clean checkout
  # with nothing applied -- which is what lets CI plan every PR.
  mock_outputs = {
    vpc_id             = "vpc-mock"
    public_subnet_ids  = ["subnet-mock-a", "subnet-mock-b"]
    private_subnet_ids = ["subnet-mock-c", "subnet-mock-d"]
    vpc_cidr           = "10.20.0.0/16"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
}

inputs = {
  vpc_id             = dependency.network.outputs.vpc_id
  public_subnet_ids  = dependency.network.outputs.public_subnet_ids
  private_subnet_ids = dependency.network.outputs.private_subnet_ids

  container_image = "orders-api:latest" # replaced with the ECR URI in CI
}
