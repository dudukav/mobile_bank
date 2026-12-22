#!/usr/bin/env bash
set -euo pipefail

K8S_VERSION="1.30.0"
APP_CHART="deploy/mobile-bank"
ISTIO_VERSION="1.24.2"
ISTIO_REPOSITORY="oci://ghcr.io/istio/release/charts"
MONITORING_VERSION="67.9.0"

run_with_retry() {
  local attempt
  for attempt in 1 2 3; do
    if "$@"; then
      return 0
    fi
    echo "Повтор загрузки внешнего чарта: $attempt/3" >&2
    sleep 2
  done
  return 1
}

for command_name in helm kubeconform terraform; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "Не найден обязательный инструмент: $command_name" >&2
    exit 1
  fi
done

for environment in dev prod; do
  values="$APP_CHART/values-$environment.yaml"
  helm lint "$APP_CHART" -f "$values"
  helm template "mobile-bank-$environment" "$APP_CHART" -f "$values" |
    kubeconform -strict -kubernetes-version "$K8S_VERSION" -ignore-missing-schemas
done

run_with_retry helm template istio-base "$ISTIO_REPOSITORY/base" \
  --version "$ISTIO_VERSION" --namespace istio-system \
  --kube-version "$K8S_VERSION" >/dev/null

for environment in dev prod; do
  run_with_retry helm template istiod "$ISTIO_REPOSITORY/istiod" \
    --version "$ISTIO_VERSION" --namespace istio-system \
    --kube-version "$K8S_VERSION" \
    -f infra/platform/istiod-values.yaml \
    -f "infra/platform/istiod-values-$environment.yaml" >/dev/null

  gateway_args=(--version "$ISTIO_VERSION" --namespace istio-ingress
    --kube-version "$K8S_VERSION"
    -f infra/platform/gateway-values.yaml
    -f "infra/platform/gateway-values-$environment.yaml"
    --set-string service.loadBalancerIP=192.0.2.10)
  if [[ "$(helm version --template '{{.Version}}')" == v4.* ]]; then
    gateway_args+=(--skip-schema-validation)
  fi
  run_with_retry helm template istio-ingressgateway "$ISTIO_REPOSITORY/gateway" \
    "${gateway_args[@]}" >/dev/null
done

for environment in dev prod; do
  output_file="$(mktemp)"
  run_with_retry helm template prometheus-stack \
    oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
    --version "$MONITORING_VERSION" \
    --namespace monitoring \
    --include-crds \
    --kube-version "$K8S_VERSION" \
    -f "infra/platform/monitoring-values-$environment.yaml" >"$output_file"

  grep -q '^[[:space:]]*kind: CustomResourceDefinition$' "$output_file"
  grep -q '^[[:space:]]*kind: Prometheus$' "$output_file"
  grep -q '^[[:space:]]*kind: ServiceMonitor$' "$output_file"
  grep -q '^[[:space:]]*kind: PodMonitor$' "$output_file"
  grep -q '^[[:space:]]*kind: PrometheusRule$' "$output_file"
  grep -q '^[[:space:]]*kind: Deployment$' "$output_file"
  rm -f "$output_file"
done

terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform validate
terraform -chdir=infra/platform init -backend=false
terraform -chdir=infra/platform validate

echo "Все локальные проверки выполнены успешно"
