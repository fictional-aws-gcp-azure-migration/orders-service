# ALB fronting the Fargate service, plus the three security groups.
#
# Traffic path: internet -> ALB (public subnets) -> Fargate task (public subnet,
# no public ingress except from the ALB) -> RDS (private subnet, ingress only
# from the task). Each hop is locked to the previous one's security group.

resource "aws_security_group" "alb" {
  # checkov:skip=CKV_AWS_260:Public internet-facing ALB; ingress from 0.0.0.0/0 on port 80 is the intended design.
  # checkov:skip=CKV_AWS_382:ALB must reach its targets; egress is scoped by the task SG's ingress rule.
  name        = "${local.name}-alb"
  description = "Public ingress to the orders ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "To the Fargate tasks"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "task" {
  # checkov:skip=CKV_AWS_382:With no NAT, the task reaches ECR/SSM/inventory over its public IP, which needs open egress. Ingress is locked to the ALB SG.
  name        = "${local.name}-task"
  description = "Fargate task; ingress only from the ALB"
  vpc_id      = var.vpc_id

  ingress {
    description     = "App port from the ALB only"
    from_port       = 8000
    to_port         = 8000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description = "Outbound (RDS, SSM, inventory API, ECR)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "RDS; ingress only from the Fargate task"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Postgres from the task only"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.task.id]
  }
}

resource "aws_lb" "this" {
  # checkov:skip=CKV2_AWS_28:No WAF for a demo; a public production ALB would front a WAF.
  # checkov:skip=CKV_AWS_150:Deletion protection off so the demo tears down cleanly.
  # checkov:skip=CKV2_AWS_20:HTTP-only for a demo (no domain/cert); production would redirect 80->443.
  # checkov:skip=CKV_AWS_91:Access logging would add an S3 log bucket; VPC flow logs already provide network visibility for the demo.
  name                       = local.name
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
}

resource "aws_lb_target_group" "this" {
  name        = local.name
  port        = 8000
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip" # Fargate awsvpc networking

  health_check {
    path                = "/health"
    healthy_threshold   = 2
    unhealthy_threshold = 3
    interval            = 15
    timeout             = 5
    matcher             = "200"
  }
}

resource "aws_lb_listener" "http" {
  # checkov:skip=CKV_AWS_2:HTTP-only for a demo; no domain or ACM cert. Production terminates TLS here.
  # checkov:skip=CKV_AWS_103:TLS listener policy N/A without an HTTPS listener (see above).
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }
}
