# RDS PostgreSQL for orders.
#
# Two settings here exist for Phase 2 migration reasons and are cheap now:
#   * rds.logical_replication = 1 -- required by both GCP DMS and Azure's
#     Flexible Server migration service, and it needs a reboot to take effect.
#     Enabling it now means zero source downtime at migration time.
#   * The app schema already gives every table a primary key (see
#     app/schema.sql), without which logical replication silently drops UPDATEs
#     and DELETEs.

terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

locals {
  name    = "${var.team}-${var.environment}"
  db_name = "orders"
  db_user = "orders"
}

resource "aws_db_subnet_group" "this" {
  name       = local.name
  subnet_ids = var.private_subnet_ids
}

resource "aws_db_parameter_group" "this" {
  name   = local.name
  family = "postgres16"

  parameter {
    name         = "rds.logical_replication"
    value        = "1"
    apply_method = "pending-reboot" # static parameter; takes effect on reboot
  }
}

resource "random_password" "db" {
  length  = 24
  special = false
}

# The DB credential lives in Secrets Manager and is injected into the task at
# runtime -- never rendered into the task definition or an env var in state.
resource "aws_secretsmanager_secret" "db" {
  # checkov:skip=CKV2_AWS_57:Automatic rotation is out of scope for a demo; the rotation Lambda + schedule would be added in production.
  # checkov:skip=CKV_AWS_149:AWS-managed encryption is used; a customer-managed CMK adds key-management cost without benefit at demo scale.
  name                    = "${local.name}/db"
  recovery_window_in_days = 0 # demo: allow immediate delete on teardown
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret.db.id
  secret_string = jsonencode({
    username = local.db_user
    password = random_password.db.result
    dbname   = local.db_name
  })
}

resource "aws_db_instance" "this" {
  # checkov:skip=CKV_AWS_157:Single-AZ is a deliberate cost choice for a demo; production would enable Multi-AZ.
  # checkov:skip=CKV_AWS_354:Performance Insights encryption with a CMK is out of scope; AWS-managed encryption is used.
  # checkov:skip=CKV_AWS_118:Enhanced monitoring is out of scope for a demo.
  # checkov:skip=CKV_AWS_293:Deletion protection is off so the demo tears down cleanly; production would enable it.
  identifier     = local.name
  engine         = "postgres"
  engine_version = "16.4"
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = local.db_name
  username = local.db_user
  password = random_password.db.result

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.this.name

  multi_az                   = false # cost: single-AZ for a demo (see skip above)
  publicly_accessible        = false
  backup_retention_period    = 7
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true
  deletion_protection        = false # demo: allow teardown
  skip_final_snapshot        = true

  # Observability, both cheap and free at this scale.
  enabled_cloudwatch_logs_exports = ["postgresql"]
  performance_insights_enabled    = true

  iam_database_authentication_enabled = true
}
