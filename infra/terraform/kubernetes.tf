resource "yandex_kubernetes_cluster" "main" {
  name                    = local.name
  description             = "Кластер мобильного банка ${var.environment}"
  network_id              = yandex_vpc_network.main.id
  service_account_id      = yandex_iam_service_account.kubernetes.id
  node_service_account_id = yandex_iam_service_account.kubernetes.id
  release_channel         = "STABLE"
  network_policy_provider = "CALICO"

  master {
    version   = var.kubernetes_version
    public_ip = true

    dynamic "zonal" {
      for_each = local.production ? [] : [var.zones[0]]
      content {
        zone      = zonal.value
        subnet_id = yandex_vpc_subnet.zones[zonal.value].id
      }
    }

    dynamic "regional" {
      for_each = local.production ? [1] : []
      content {
        region = var.region

        dynamic "location" {
          for_each = toset(var.zones)
          content {
            zone      = location.value
            subnet_id = yandex_vpc_subnet.zones[location.value].id
          }
        }
      }
    }

    security_group_ids = [yandex_vpc_security_group.cluster.id]

    maintenance_policy {
      auto_upgrade = true

      maintenance_window {
        day        = "sunday"
        start_time = "02:00"
        duration   = "3h"
      }
    }
  }

  depends_on = [yandex_resourcemanager_folder_iam_member.kubernetes_roles]
}

resource "yandex_kubernetes_node_group" "zones" {
  for_each = local.zone_map

  cluster_id  = yandex_kubernetes_cluster.main.id
  name        = "${local.name}-${each.key}"
  description = "Узлы ${each.key}"
  version     = var.kubernetes_version

  instance_template {
    platform_id = "standard-v3"

    network_interface {
      nat        = true
      subnet_ids = [yandex_vpc_subnet.zones[each.key].id]
      security_group_ids = [
        yandex_vpc_security_group.cluster.id,
        yandex_vpc_security_group.ingress_nodes.id,
      ]
    }

    resources {
      cores         = var.node_cores
      core_fraction = 100
      memory        = var.node_memory_gb
    }

    boot_disk {
      type = "network-ssd"
      size = var.node_disk_gb
    }

    scheduling_policy {
      preemptible = false
    }

    container_runtime {
      type = "containerd"
    }
  }

  scale_policy {
    fixed_scale {
      size = var.node_count_per_zone
    }
  }

  allocation_policy {
    location {
      zone = each.key
    }
  }

  maintenance_policy {
    auto_upgrade = true
    auto_repair  = true

    maintenance_window {
      day        = "sunday"
      start_time = "03:00"
      duration   = "3h"
    }
  }

  labels = {
    environment = var.environment
    zone        = each.key
  }
}
