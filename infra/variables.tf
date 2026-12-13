variable "aws_region" {
  type    = string
  default = "ap-southeast-1"
}

variable "project_name" {
  type    = string
  default = "stock-cloud-lab"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.project_name))
    error_message = "Use 3–31 lowercase letters, digits or hyphens, beginning with a letter."
  }
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "github_oidc_provider_arn" {
  description = "Optional ARN of an existing GitHub OIDC provider in this AWS account."
  type        = string
  default     = ""
}

variable "github_repository" {
  description = "Case-sensitive GitHub owner/repository allowed to deploy from main."
  type        = string
  default     = "Reyhanhad/stock-cloud-infra"
}
