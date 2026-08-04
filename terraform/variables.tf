variable "aws_region" {
  description = "this variable points to configuration of aws region"
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "this variable points to my project name"
  type        = string
  default     = "devops-k8s"
}

variable "instance_type" {
  description = "this variable points to ec2 type"
  type        = string
  default     = "t3.small"
}

variable "worker_count" {
  description = "this variable points to worker nodes"
  type        = number
  default     = 1
}

variable "allowed_ssh_cidr" {
  description = "this variable points to ssh"
  type        = string
  default     = null
}

variable "jenkins_instance_type" {
  description = "this variable points jenkins instance configuration"
  default     = "c7i-flex.large"
  type        = string
}

variable "large_worker_instance_type" {
  description = "instance type for the larger worker (heavy workloads like SonarQube)"
  type        = string
  default     = "c7i-flex.large"
}