locals {
  istio_repository = "oci://ghcr.io/istio/release/charts"
}

resource "helm_release" "istio_base" {
  name             = "istio-base"
  repository       = local.istio_repository
  chart            = "base"
  version          = var.istio_chart_version
  namespace        = "istio-system"
  create_namespace = true
  atomic           = true
  wait             = true
  timeout          = 600
}

resource "helm_release" "istiod" {
  name             = "istiod"
  repository       = local.istio_repository
  chart            = "istiod"
  version          = var.istio_chart_version
  namespace        = "istio-system"
  create_namespace = true
  atomic           = true
  wait             = true
  timeout          = 600

  values = [
    file("${path.module}/istiod-values.yaml"),
    file("${path.module}/istiod-values-${var.environment}.yaml"),
  ]

  depends_on = [helm_release.istio_base]
}

resource "helm_release" "gateway" {
  name             = "istio-ingressgateway"
  repository       = local.istio_repository
  chart            = "gateway"
  version          = var.istio_chart_version
  namespace        = "istio-ingress"
  create_namespace = true
  atomic           = true
  wait             = true
  timeout          = 600

  values = [
    file("${path.module}/gateway-values.yaml"),
    file("${path.module}/gateway-values-${var.environment}.yaml"),
    yamlencode({ service = { loadBalancerIP = var.load_balancer_ip } }),
  ]

  depends_on = [helm_release.istiod]
}
