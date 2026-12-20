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

  values = [yamlencode({
    pilot = {
      autoscaleEnabled = false
      replicaCount     = var.istiod_replicas
      resources = {
        requests = {
          cpu    = var.istiod_cpu_request
          memory = var.istiod_memory_request
        }
      }
    }
    meshConfig = {
      enablePrometheusMerge = false
    }
    global = {
      proxy = {
        resources = {
          requests = {
            cpu    = "100m"
            memory = "128Mi"
          }
        }
      }
    }
  })]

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

  values = [yamlencode({
    labels = {
      app   = "istio-ingressgateway"
      istio = "ingressgateway"
    }
    podAnnotations = {
      "prometheus.io/scrape" = "false"
    }
    replicaCount = var.gateway_replicas
    autoscaling = {
      enabled = false
    }
    service = {
      type                  = "LoadBalancer"
      loadBalancerIP        = var.load_balancer_ip
      externalTrafficPolicy = "Local"
      annotations = {
        "yandex.cloud/load-balancer-type" = "external"
      }
    }
    resources = {
      requests = {
        cpu    = var.gateway_cpu_request
        memory = var.gateway_memory_request
      }
    }
  })]

  depends_on = [helm_release.istiod]
}
