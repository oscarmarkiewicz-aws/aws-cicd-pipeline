variable "region" {
  description = "AWS region"
  type        = string
  default     = "eu-west-3"
}

variable "state_bucket" {
  description = "Shared Terraform state bucket, used to read the platform dev network outputs"
  type        = string
}

variable "container_port" {
  description = "Port the API listens on"
  type        = number
  default     = 3000
}

variable "cpu" {
  description = "Fargate task CPU units"
  type        = number
  default     = 256
}

variable "memory" {
  description = "Fargate task memory (MiB)"
  type        = number
  default     = 512
}

variable "log_retention_days" {
  description = "Retention of the container log group"
  type        = number
  default     = 7
}
