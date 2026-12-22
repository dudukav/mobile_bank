resource "yandex_mdb_postgresql_cluster" "financial" {
  name                = "${local.name}-financial"
  environment         = local.production ? "PRODUCTION" : "PRESTABLE"
  network_id          = yandex_vpc_network.main.id
  security_group_ids  = [yandex_vpc_security_group.cluster.id]
  deletion_protection = local.production

  config {
    version                   = "17"
    backup_retain_period_days = local.production ? 35 : 7

    resources {
      resource_preset_id = local.production ? "s3-c8-m32" : "s3-c2-m8"
      disk_type_id       = local.production ? "network-ssd-nonreplicated" : "network-ssd"
      disk_size          = var.postgres_disk_gb
    }
  }

  dynamic "host" {
    for_each = toset(var.zones)
    content {
      zone      = host.value
      subnet_id = yandex_vpc_subnet.zones[host.value].id
    }
  }
}

resource "yandex_mdb_postgresql_database" "financial" {
  cluster_id = yandex_mdb_postgresql_cluster.financial.id
  name       = "financial"
  owner      = yandex_mdb_postgresql_user.application.name
}

resource "yandex_mdb_postgresql_cluster" "operational" {
  name                = "${local.name}-operational"
  environment         = local.production ? "PRODUCTION" : "PRESTABLE"
  network_id          = yandex_vpc_network.main.id
  security_group_ids  = [yandex_vpc_security_group.cluster.id]
  deletion_protection = local.production

  config {
    version                   = "17"
    backup_retain_period_days = local.production ? 35 : 7

    resources {
      resource_preset_id = local.production ? "s3-c4-m16" : "s3-c2-m8"
      disk_type_id       = "network-ssd"
      disk_size          = var.operational_postgres_disk_gb
    }
  }

  dynamic "host" {
    for_each = toset(var.zones)
    content {
      zone      = host.value
      subnet_id = yandex_vpc_subnet.zones[host.value].id
    }
  }
}

resource "yandex_mdb_postgresql_database" "operational" {
  cluster_id = yandex_mdb_postgresql_cluster.operational.id
  name       = "operational"
  owner      = yandex_mdb_postgresql_user.operational.name
}

resource "yandex_mdb_postgresql_user" "application" {
  cluster_id = yandex_mdb_postgresql_cluster.financial.id
  name       = "mobile_bank"
  password   = var.postgres_password
}

resource "yandex_mdb_postgresql_user" "operational" {
  cluster_id = yandex_mdb_postgresql_cluster.operational.id
  name       = "mobile_bank"
  password   = var.postgres_password
}

resource "yandex_mdb_clickhouse_cluster" "history" {
  name                = "${local.name}-history"
  environment         = local.production ? "PRODUCTION" : "PRESTABLE"
  network_id          = yandex_vpc_network.main.id
  security_group_ids  = [yandex_vpc_security_group.cluster.id]
  deletion_protection = local.production

  clickhouse {
    resources {
      resource_preset_id = local.production ? "s3-c8-m32" : "s3-c2-m8"
      disk_type_id       = local.production ? "network-ssd-nonreplicated" : "network-ssd"
      disk_size          = var.clickhouse_disk_gb
    }
  }

  dynamic "host" {
    for_each = toset(var.zones)
    content {
      type       = "CLICKHOUSE"
      zone       = host.value
      subnet_id  = yandex_vpc_subnet.zones[host.value].id
      shard_name = "shard1"
    }
  }
}

resource "yandex_mdb_kafka_cluster" "events" {
  name                = "${local.name}-events"
  environment         = local.production ? "PRODUCTION" : "PRESTABLE"
  network_id          = yandex_vpc_network.main.id
  subnet_ids          = [for subnet in yandex_vpc_subnet.zones : subnet.id]
  security_group_ids  = [yandex_vpc_security_group.cluster.id]
  deletion_protection = local.production

  config {
    version          = "3.9"
    brokers_count    = local.production ? 3 : 1
    zones            = var.zones
    assign_public_ip = false
    schema_registry  = true

    kafka {
      resources {
        resource_preset_id = local.production ? "s3-c4-m16" : "s3-c2-m8"
        disk_type_id       = "network-ssd"
        disk_size          = var.kafka_disk_gb
      }
    }
  }
}

resource "yandex_mdb_redis_cluster" "cache" {
  name                = "${local.name}-cache"
  environment         = local.production ? "PRODUCTION" : "PRESTABLE"
  network_id          = yandex_vpc_network.main.id
  security_group_ids  = [yandex_vpc_security_group.cluster.id]
  deletion_protection = local.production
  tls_enabled         = true

  resources {
    resource_preset_id = local.production ? "hm3-c2-m8" : "hm3-c1-m2"
    disk_type_id       = "network-ssd"
    disk_size          = 32
  }

  config {
    version          = "7.2"
    password         = var.redis_password
    maxmemory_policy = "ALLKEYS_LRU"
  }

  dynamic "host" {
    for_each = toset(var.zones)
    content {
      zone      = host.value
      subnet_id = yandex_vpc_subnet.zones[host.value].id
    }
  }
}
