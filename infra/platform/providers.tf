provider "helm" {
  kubernetes {
    host                   = var.cluster_host
    cluster_ca_certificate = base64decode(var.cluster_ca_certificate_base64)
    token                  = var.cluster_token
  }
}
