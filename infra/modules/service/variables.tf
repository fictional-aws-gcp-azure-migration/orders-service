variable "team" {
  type = string
}

variable "environment" {
  type    = string
  default = "dev"
}

variable "region" {
  type = string
}

# ----- network (from the network module via a Terragrunt dependency) ---------
variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "private_subnet_ids" {
  type = list(string)
}

# ----- app -------------------------------------------------------------------
variable "container_image" {
  type        = string
  description = "ECR image URI for orders-api. Pushed by CI before apply."
  default     = "orders-api:latest"
}

variable "desired_count" {
  type    = number
  default = 1
}

variable "task_cpu" {
  type    = number
  default = 256 # 0.25 vCPU
}

variable "task_memory" {
  type    = number
  default = 512
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "inventory_url_param" {
  type        = string
  default     = "/platform/inventory/api-url"
  description = "SSM path where the inventory team publishes its API URL."
}
