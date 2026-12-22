resource "yandex_vpc_network" "main" {
  name = local.name
}

resource "yandex_vpc_subnet" "zones" {
  for_each = local.zone_map

  name           = "${local.name}-${each.key}"
  zone           = each.key
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = each.value.cidr
}

resource "yandex_vpc_security_group" "cluster" {
  name       = "${local.name}-cluster"
  network_id = yandex_vpc_network.main.id

  ingress {
    protocol       = "ANY"
    description    = "Внутренний трафик между узлами и managed-сервисами"
    v4_cidr_blocks = flatten(var.subnet_cidrs)
    from_port      = 0
    to_port        = 65535
  }

  ingress {
    description       = "Проверки состояния балансировщика"
    protocol          = "TCP"
    predefined_target = "loadbalancer_healthchecks"
    from_port         = 0
    to_port           = 65535
  }

  ingress {
    protocol       = "TCP"
    description    = "Kubernetes API"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 443
  }

  egress {
    protocol       = "ANY"
    description    = "Исходящие подключения приложений и провайдеров"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 0
    to_port        = 65535
  }
}

resource "yandex_vpc_address" "ingress" {
  name = "${local.name}-ingress"

  external_ipv4_address {
    zone_id = var.zones[0]
  }
}

resource "yandex_vpc_security_group" "ingress_nodes" {
  name       = "${local.name}-ingress-nodes"
  network_id = yandex_vpc_network.main.id

  ingress {
    description    = "HTTPS через NodePort Istio Gateway"
    protocol       = "TCP"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 30443
  }
}
