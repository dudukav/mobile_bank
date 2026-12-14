output "kubernetes_cluster_id" {
  value = yandex_kubernetes_cluster.main.id
}

output "kubernetes_endpoint" {
  value = yandex_kubernetes_cluster.main.master[0].external_v4_endpoint
}

output "kubernetes_ca_certificate" {
  value     = yandex_kubernetes_cluster.main.master[0].cluster_ca_certificate
  sensitive = true
}

output "ingress_public_ip" {
  value = yandex_vpc_address.ingress.external_ipv4_address[0].address
}

output "financial_postgresql_hosts" {
  value = yandex_mdb_postgresql_cluster.financial.host[*].fqdn
}

output "operational_postgresql_hosts" {
  value = yandex_mdb_postgresql_cluster.operational.host[*].fqdn
}

output "clickhouse_hosts" {
  value = yandex_mdb_clickhouse_cluster.history.host[*].fqdn
}

output "kafka_cluster_id" {
  value = yandex_mdb_kafka_cluster.events.id
}

output "redis_hosts" {
  value = yandex_mdb_redis_cluster.cache.host[*].fqdn
}
