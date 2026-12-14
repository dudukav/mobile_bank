variable "environment" {
  description = "Имя окружения"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment должен быть dev или prod"
  }
}

variable "cloud_id" {
  description = "Идентификатор облака Yandex Cloud"
  type        = string
}

variable "folder_id" {
  description = "Идентификатор каталога Yandex Cloud"
  type        = string
}

variable "region" {
  type    = string
  default = "ru-central1"
}

variable "zones" {
  description = "Зоны доступности окружения"
  type        = list(string)
}

variable "subnet_cidrs" {
  description = "CIDR подсетей в том же порядке, что zones"
  type        = list(list(string))
}

variable "kubernetes_version" {
  type    = string
  default = "1.30"
}

variable "node_count_per_zone" {
  type = number
}

variable "node_cores" {
  type = number
}

variable "node_memory_gb" {
  type = number
}

variable "node_disk_gb" {
  type = number
}

variable "postgres_disk_gb" {
  type = number
}

variable "operational_postgres_disk_gb" {
  type = number
}

variable "clickhouse_disk_gb" {
  type = number
}

variable "kafka_disk_gb" {
  type = number
}

variable "postgres_password" {
  description = "Пароль владельца PostgreSQL, передаётся через TF_VAR_postgres_password"
  type        = string
  sensitive   = true
}

variable "clickhouse_password" {
  description = "Пароль ClickHouse, передаётся через TF_VAR_clickhouse_password"
  type        = string
  sensitive   = true
}

variable "redis_password" {
  description = "Пароль Redis, передаётся через TF_VAR_redis_password"
  type        = string
  sensitive   = true
}

locals {
  name = "mobile-bank-${var.environment}"
  zone_map = {
    for index, zone in var.zones : zone => {
      cidr = var.subnet_cidrs[index]
    }
  }
  production = var.environment == "prod"
}
