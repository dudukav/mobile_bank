resource "yandex_iam_service_account" "kubernetes" {
  name = "${local.name}-kubernetes"
}

resource "yandex_resourcemanager_folder_iam_member" "kubernetes_roles" {
  for_each = toset([
    "container-registry.images.puller",
    "editor",
    "load-balancer.admin",
    "vpc.publicAdmin"
  ])

  folder_id = var.folder_id
  role      = each.value
  member    = "serviceAccount:${yandex_iam_service_account.kubernetes.id}"
}
