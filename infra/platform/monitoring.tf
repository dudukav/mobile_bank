resource "helm_release" "prometheus_stack" {
  name             = "prometheus-stack"
  repository       = "oci://ghcr.io/prometheus-community/charts"
  chart            = "kube-prometheus-stack"
  version          = var.monitoring_chart_version
  namespace        = "monitoring"
  create_namespace = true
  atomic           = true
  wait             = true
  timeout          = 900

  values = [file("${path.module}/${var.monitoring_values_file}")]

  depends_on = [helm_release.gateway]
}
