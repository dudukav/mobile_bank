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

terraform -chdir=infra/terraform init -backend=false
terraform -chdir=infra/terraform validate
terraform -chdir=infra/platform init -backend=false
terraform -chdir=infra/platform validate

for chart in base istiod gateway; do
  namespace="istio-system"
  if [[ "$chart" == "gateway" ]]; then
    namespace="istio-ingress"
    if [[ "$(helm version --template '{{.Version}}')" == v4.* ]]; then
      run_with_retry helm template "istio-$chart" "$ISTIO_REPOSITORY/$chart" \
        --version "$ISTIO_VERSION" \
        --namespace "$namespace" \
        --skip-schema-validation >/dev/null
      continue
    fi
  fi

  run_with_retry helm template "istio-$chart" "$ISTIO_REPOSITORY/$chart" \
    --version "$ISTIO_VERSION" \
    --namespace "$namespace" >/dev/null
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

echo "Все локальные проверки выполнены успешно"
