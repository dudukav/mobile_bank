#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
K8S_VERSION=1.30.0
ISTIO_VERSION=1.26.4
MONITORING_VERSION=67.9.0
ARGOCD_VERSION=v2.13.3
APP_CHART=deploy/mobile-bank

for tool in helm kubectl kubeconform promtool ruby curl; do
  command -v "$tool" >/dev/null || { echo "Не найден инструмент: $tool" >&2; exit 1; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# При повторном запуске можно использовать уже скачанные чарты и CRD.
downloads="${DZ4_DOWNLOAD_DIR:-$work/downloads}"
mkdir -p "$downloads" "$work/schemas" "$work/rendered" "$work/rules"

pull_chart() {
  local repository="$1" chart="$2" version="$3"
  local archive="$downloads/$chart-$version.tgz"
  [[ -s "$archive" ]] && return 0
  if helm pull "$repository/$chart" --version "$version" --destination "$downloads"; then
    return 0
  fi

  # Если OCI-клиент Helm не смог скачать слой, получаем тот же публичный
  # OCI-артефакт напрямую по IPv4 и проверяем его хэш из манифеста.
  local repo_path="${repository#oci://ghcr.io/}/$chart"
  local token digest hash
  token="$(curl -4 -fsSL --retry 2 --max-time 60 \
    "https://ghcr.io/token?service=ghcr.io&scope=repository:$repo_path:pull" |
    ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("token")')"
  digest="$(curl -4 -fsSL --retry 2 --max-time 60 -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.manifest.v1+json' "https://ghcr.io/v2/$repo_path/manifests/$version" |
    ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("layers").find { |layer| layer["mediaType"] == "application/vnd.cncf.helm.chart.content.v1.tar+gzip" }.fetch("digest")')"
  curl -4 -fsSL --retry 2 --max-time 120 -H "Authorization: Bearer $token" \
    "https://ghcr.io/v2/$repo_path/blobs/$digest" -o "$archive.part"
  hash="sha256:$(ruby -rdigest -e 'puts Digest::SHA256.file(ARGV[0]).hexdigest' "$archive.part")"
  [[ "$hash" == "$digest" ]]
  mv "$archive.part" "$archive"
}

istio_repo=oci://ghcr.io/istio/release/charts
pull_chart "$istio_repo" base "$ISTIO_VERSION"
pull_chart "$istio_repo" istiod "$ISTIO_VERSION"
pull_chart "$istio_repo" gateway "$ISTIO_VERSION"
pull_chart oci://ghcr.io/prometheus-community/charts kube-prometheus-stack "$MONITORING_VERSION"

for crd in application appproject; do
  if [[ ! -s "$downloads/$crd-crd.yaml" ]]; then
    curl -4 -fsSL --retry 3 --max-time 90 "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/crds/$crd-crd.yaml" \
      -o "$downloads/$crd-crd.yaml"
  fi
done

kubernetes_crd="$downloads/kubernetes-crd-$K8S_VERSION.json"
if [[ ! -s "$kubernetes_crd" ]]; then
  curl -4 -fsSL --retry 3 --max-time 90 "https://raw.githubusercontent.com/kubernetes/kubernetes/v$K8S_VERSION/api/openapi-spec/v3/apis__apiextensions.k8s.io__v1_openapi.json" \
    -o "$kubernetes_crd"
fi

# Параметры релизов берутся из тех же tfvars, что использует Terraform.
tfvar() {
  awk -F= -v key="$2" '$1 ~ "^[[:space:]]*" key "[[:space:]]*$" {
    sub(/^[[:space:]]+/, "", $2); sub(/[[:space:]]+$/, "", $2); gsub(/"/, "", $2); print $2
  }' "$1"
}

for environment in dev prod; do
  vars="infra/platform/envs/$environment.tfvars"
  values="$APP_CHART/values-$environment.yaml"

  helm lint "$APP_CHART" -f "$values" --kube-version "$K8S_VERSION"
  helm template "mobile-bank-$environment" "$APP_CHART" -f "$values" --kube-version "$K8S_VERSION" \
    > "$work/rendered/app-$environment.yaml"
  kubectl kustomize "monitoring/$environment" > "$work/rendered/monitoring-$environment.yaml"

  base="$downloads/base-$ISTIO_VERSION.tgz"
  helm lint "$base" --kube-version "$K8S_VERSION"
  helm template istio-base "$base" --namespace istio-system --include-crds \
    --kube-version "$K8S_VERSION" > "$work/rendered/base-$environment.yaml"

  istiod="$downloads/istiod-$ISTIO_VERSION.tgz"
  istiod_args=(
    --set pilot.autoscaleEnabled=false
    --set "pilot.replicaCount=$(tfvar "$vars" istiod_replicas)"
    --set-string "pilot.resources.requests.cpu=$(tfvar "$vars" istiod_cpu_request)"
    --set-string "pilot.resources.requests.memory=$(tfvar "$vars" istiod_memory_request)"
    --set-string global.proxy.resources.requests.cpu=100m
    --set-string global.proxy.resources.requests.memory=128Mi
    --set meshConfig.enablePrometheusMerge=false
  )
  helm lint "$istiod" "${istiod_args[@]}" --kube-version "$K8S_VERSION"
  helm template istiod "$istiod" "${istiod_args[@]}" --namespace istio-system --include-crds \
    --kube-version "$K8S_VERSION" > "$work/rendered/istiod-$environment.yaml"

  gateway="$downloads/gateway-$ISTIO_VERSION.tgz"
  gateway_args=(
    --set "replicaCount=$(tfvar "$vars" gateway_replicas)"
    --set autoscaling.enabled=false
    --set-string service.type=LoadBalancer
    --set-string service.loadBalancerIP=192.0.2.10
    --set-string service.externalTrafficPolicy=Local
    --set-json 'service.annotations={"yandex.cloud/load-balancer-type":"external"}'
    --set-json 'labels={"app":"istio-ingressgateway","istio":"ingressgateway"}'
    --set-json 'podAnnotations={"prometheus.io/scrape":"false"}'
    --set-string "resources.requests.cpu=$(tfvar "$vars" gateway_cpu_request)"
    --set-string "resources.requests.memory=$(tfvar "$vars" gateway_memory_request)"
  )
  helm lint "$gateway" "${gateway_args[@]}" --kube-version "$K8S_VERSION"
  helm template istio-ingressgateway "$gateway" "${gateway_args[@]}" --namespace istio-ingress \
    --kube-version "$K8S_VERSION" > "$work/rendered/gateway-$environment.yaml"

  stack="$downloads/kube-prometheus-stack-$MONITORING_VERSION.tgz"
  monitoring_values="infra/platform/monitoring-values-$environment.yaml"
  helm lint "$stack" -f "$monitoring_values" --kube-version "$K8S_VERSION"
  helm template prometheus-stack "$stack" -f "$monitoring_values" --namespace monitoring \
    --include-crds --kube-version "$K8S_VERSION" > "$work/rendered/stack-$environment.yaml"
done

ruby scripts/crd-schemas.rb "$work/schemas" "$kubernetes_crd" \
  "$work/rendered/base-dev.yaml" "$work/rendered/stack-dev.yaml" \
  "$downloads/application-crd.yaml" "$downloads/appproject-crd.yaml"

schema_locations=(-schema-location "$work/schemas/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json")
if [[ -n "${DZ4_K8S_SCHEMA_DIR:-}" ]]; then
  schema_locations+=(-schema-location "$DZ4_K8S_SCHEMA_DIR/{{.ResourceKind}}{{.KindSuffix}}.json")
fi
kubeconform -strict -summary -kubernetes-version "$K8S_VERSION" \
  "${schema_locations[@]}" -schema-location default "$work/rendered" deploy/argocd

ruby scripts/extract-rules.rb "$work/rules" "$work/rendered/monitoring-dev.yaml" "$work/rendered/monitoring-prod.yaml"
promtool check rules "$work/rules/"*.yaml

# В правилах upstream для API server один record разделён по непересекающимся
# HTTP-кодам. Проверяем синтаксис правил платформы, не отключая lint своих правил.
ruby scripts/extract-rules.rb "$work/platform-rules" "$work/rendered/stack-dev.yaml" "$work/rendered/stack-prod.yaml"
promtool check rules --lint=none "$work/platform-rules/"*.yaml

command -v terraform >/dev/null || { echo "Не найден инструмент: terraform" >&2; exit 1; }
TF_DATA_DIR="$work/terraform-platform" terraform -chdir=infra/platform init -backend=false -lockfile=readonly
TF_DATA_DIR="$work/terraform-platform" terraform -chdir=infra/platform validate
echo "Все локальные проверки выполнены успешно"
