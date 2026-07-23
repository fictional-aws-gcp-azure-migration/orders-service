# ECS Fargate service running orders-api.
#
# This is the containerized half of the portfolio (inventory is serverless). The
# same FastAPI image that runs under `docker compose` locally runs here -- the
# Phase 2 move to Kubernetes is a redeploy of this image, not a rewrite.

data "aws_ssm_parameter" "inventory_url" {
  # The cross-team contract: read the URL the inventory team publishes. Orders
  # never reads inventory's Terraform state. See platform/docs/adr/0002.
  name = var.inventory_url_param
}

resource "aws_ecs_cluster" "this" {
  name = local.name
  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

# ----- task execution role (pull image, read the DB secret, write logs) ------
resource "aws_iam_role" "execution" {
  name = "${local.name}-exec"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secret" {
  name = "${local.name}-exec-secret"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = aws_secretsmanager_secret.db.arn
    }]
  })
}

# ----- task role (the app's own AWS permissions at runtime) ------------------
resource "aws_iam_role" "task" {
  name = "${local.name}-task"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "task" {
  name = "${local.name}-task"
  role = aws_iam_role.task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "PublishOrderEvents"
        Effect   = "Allow"
        Action   = ["sqs:SendMessage", "sqs:GetQueueUrl"]
        Resource = "arn:aws:sqs:${var.region}:*:order-placed"
      },
      {
        Sid      = "ReadInventoryContract"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = "arn:aws:ssm:${var.region}:*:parameter${var.inventory_url_param}"
      },
      {
        # SigV4-signed calls to inventory's IAM-authorized API Gateway.
        Sid      = "InvokeInventoryApi"
        Effect   = "Allow"
        Action   = ["execute-api:Invoke"]
        Resource = "arn:aws:execute-api:${var.region}:*:*"
      },
    ]
  })
}

resource "aws_cloudwatch_log_group" "app" {
  # checkov:skip=CKV_AWS_338:14-day retention is a deliberate cost tradeoff for a demo; production would raise this.
  # checkov:skip=CKV_AWS_158:AWS-managed encryption; a CMK adds key-management cost without benefit at demo scale.
  name              = "/ecs/${local.name}"
  retention_in_days = 14
}

resource "aws_ecs_task_definition" "this" {
  # checkov:skip=CKV_AWS_336:A read-only root filesystem requires auditing the app's write paths (uvicorn, /tmp); deferred until validated on real ECS rather than shipped untested.
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([{
    name         = "orders-api"
    image        = var.container_image
    essential    = true
    portMappings = [{ containerPort = 8000 }]
    environment = [
      { name = "APPLY_SCHEMA", value = "1" },
      { name = "QUEUE_NAME", value = "order-placed" },
      { name = "INVENTORY_URL", value = data.aws_ssm_parameter.inventory_url.value },
      { name = "DB_HOST", value = aws_db_instance.this.address },
      { name = "DB_NAME", value = local.db_name },
    ]
    # The DB credential is injected from Secrets Manager, never placed in the
    # task definition in plaintext.
    secrets = [
      { name = "DB_SECRET", valueFrom = aws_secretsmanager_secret.db.arn },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.app.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "orders-api"
      }
    }
  }])
}

resource "aws_ecs_service" "this" {
  # checkov:skip=CKV_AWS_333:Public IP is required by the no-NAT design -- the task reaches ECR/SSM directly. Ingress is locked to the ALB SG. See platform/docs/adr/0003.
  name            = local.name
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = var.public_subnet_ids
    security_groups  = [aws_security_group.task.id]
    assign_public_ip = true # public subnet, no NAT -- this is how the task reaches ECR/SSM
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.this.arn
    container_name   = "orders-api"
    container_port   = 8000
  }

  depends_on = [aws_lb_listener.http]
}
