variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment должен быть dev или prod"
  }
}

variable "cluster_host" {
  description = "external_v4_endpoint из состояния облачной инфраструктуры"
  type        = string
}

variable "cluster_ca_certificate_base64" {
  description = "cluster_ca_certificate в base64"
  type        = string
  sensitive   = true
}

variable "cluster_token" {
  description = "Короткоживущий IAM-токен, передаётся через TF_VAR_cluster_token"
  type        = string
  sensitive   = true
}

variable "load_balancer_ip" {
  description = "Зарезервированный ingress_public_ip из состояния инфраструктуры"
  type        = string
}

variable "monitoring_values_file" {
  type = string
}

variable "istio_chart_version" {
  type    = string
  default = "1.26.4"
}

variable "monitoring_chart_version" {
  type    = string
  default = "67.9.0"
}

variable "gateway_replicas" {
  type = number
}

variable "istiod_replicas" {
  type = number
}

variable "gateway_cpu_request" {
  type = string
}

variable "gateway_memory_request" {
  type = string
}

variable "istiod_cpu_request" {
  type = string
}

variable "istiod_memory_request" {
  type = string
}
