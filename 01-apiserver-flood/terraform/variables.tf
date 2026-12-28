variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "k8s_version" {
  description = "Kubernetes version for the whole cluster"
  type        = string
  default     = "1.38.0"
}

variable "worker_count" {
  description = "Number of worker nodes"
  type        = number
  default     = 3

  validation {
    condition     = var.worker_count >= 2
    error_message = "worker_count must be at least 2, CoreDNS runs on workers 1 and 2."
  }
}

variable "my_ip" {
  description = "Your public IPv4 address, the only one allowed to reach the monitor"
  type        = string

  validation {
    condition     = can(cidrnetmask("${var.my_ip}/32"))
    error_message = "my_ip must be a plain IPv4 address, like 203.0.113.7."
  }
}

variable "ssh_public_key_path" {
  description = "Public key installed on every machine"
  type        = string
  default     = "~/.ssh/apiserver-flood.pub"
}

variable "control_plane_type" {
  description = "Instance type of the control plane"
  type        = string
  default     = "m6a.xlarge"
}

variable "worker_type" {
  description = "Instance type of the workers"
  type        = string
  default     = "m6a.large"
}

variable "monitor_type" {
  description = "Instance type of the monitor"
  type        = string
  default     = "t3.medium"
}

variable "apiserver_memory_limit" {
  description = "Memory limit of the API server, empty for no limit"
  type        = string
  default     = ""
}

variable "coredns_memory_limit" {
  description = "Memory limit of each CoreDNS pod"
  type        = string
  default     = "170Mi"
}
