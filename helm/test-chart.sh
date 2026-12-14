#!/usr/bin/env bash
#
# Tests the Helm chart with the operator and SLO checkers of this repository:
# builds their images, creates a temporary k3d cluster, installs the chart
# with these images, runs `helm test`, and deletes the cluster. On failure,
# it prints the logs of all pods that are not ready. Used locally and in CI.
#
# Your kubeconfig is not modified: the script uses its own kubeconfig file.
#
# Usage: helm/test-chart.sh [options]   (run from any directory)
#
#   -k, --keep           Keep the cluster after the tests (prints how to access it)
#   -g, --skip-gradle    Do not compile the operator, use the existing build output
#   -s, --skip-build     Do not build any images, use the ones built by a previous run
#   -n, --name NAME      Name of the k3d cluster (default: theodolite-test)
#   -f, --values FILE    Values file for the chart (default: helm/preconfigs/minimal.yaml)
#   -i, --k3s-image IMG  k3s image, i.e., Kubernetes version (default: rancher/k3s:v1.31.5-k3s1)
#   -h, --help           Show this help
#
# Requires: docker, k3d (>= 5), helm (>= 3), kubectl, and JDK 21 (unless
# --skip-gradle or --skip-build).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CLUSTER_NAME="theodolite-test"
VALUES_FILE="$REPO_ROOT/helm/preconfigs/minimal.yaml"
# Strimzi 0.38 does not run on Kubernetes >= 1.33.
K3S_IMAGE="rancher/k3s:v1.31.5-k3s1"
KEEP_CLUSTER=false
SKIP_GRADLE=false
SKIP_BUILD=false
IMAGE_TAG="dev"

usage() { sed -n '3,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -k|--keep) KEEP_CLUSTER=true ;;
    -g|--skip-gradle) SKIP_GRADLE=true ;;
    -s|--skip-build) SKIP_BUILD=true ;;
    -n|--name) CLUSTER_NAME="$2"; shift ;;
    -f|--values) VALUES_FILE="$(realpath "$2")"; shift ;;
    -i|--k3s-image) K3S_IMAGE="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

log() { echo -e "\n\033[1m==> $*\033[0m"; }

for cmd in docker k3d helm kubectl; do
  command -v "$cmd" >/dev/null || { echo "Missing required command: $cmd" >&2; exit 1; }
done

if k3d cluster list "$CLUSTER_NAME" >/dev/null 2>&1; then
  echo "k3d cluster '$CLUSTER_NAME' already exists. Delete it or choose another name with --name." >&2
  exit 1
fi

# Build images

if [[ "$SKIP_BUILD" == false ]]; then
  if [[ "$SKIP_GRADLE" == false ]]; then
    java_major=$("${JAVA_HOME:+$JAVA_HOME/bin/}java" -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | head -1)
    if [[ "${java_major:-0}" -lt 21 ]]; then
      echo "JDK 21 is required to build the operator (found: ${java_major:-none}). Set JAVA_HOME accordingly." >&2
      exit 1
    fi
    log "Building operator"
    "$REPO_ROOT/theodolite/gradlew" -p "$REPO_ROOT/theodolite" quarkusBuild
  fi

  log "Building images"
  docker build -f "$REPO_ROOT/theodolite/src/main/docker/Dockerfile.jvm" -t "theodolite:$IMAGE_TAG" "$REPO_ROOT/theodolite"
  docker build -t "theodolite-slo-checker-generic:$IMAGE_TAG" "$REPO_ROOT/slo-checker/generic"
  docker build -t "theodolite-slo-checker-lag-trend:$IMAGE_TAG" "$REPO_ROOT/slo-checker/record-lag"
fi

# Create cluster

KUBECONFIG="$(mktemp)"
export KUBECONFIG

print_diagnostics() {
  log "Pods"
  kubectl get pods --all-namespaces -o wide || return 0
  kubectl get pods --all-namespaces --no-headers \
    -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,PHASE:.status.phase' |
    while read -r namespace pod phase; do
      [[ "$phase" == "Succeeded" ]] && continue
      ready=$(kubectl get pod "$pod" -n "$namespace" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
      if [[ "$ready" != "True" ]]; then
        log "Logs of not ready pod $namespace/$pod"
        kubectl logs "$pod" -n "$namespace" --all-containers=true --ignore-errors=true --tail=200 || true
      fi
    done
}

cleanup() {
  local exit_code=$?
  if [[ "$exit_code" -ne 0 ]]; then
    print_diagnostics || true
  fi
  if [[ "$KEEP_CLUSTER" == true ]]; then
    echo
    echo "Cluster '$CLUSTER_NAME' was kept. Access it with:"
    echo "  export KUBECONFIG=$KUBECONFIG"
    echo "Delete it with:"
    echo "  k3d cluster delete $CLUSTER_NAME"
  else
    log "Deleting cluster '$CLUSTER_NAME'"
    k3d cluster delete "$CLUSTER_NAME" >/dev/null 2>&1 || true
    rm -f "$KUBECONFIG"
  fi
  if [[ "$exit_code" -eq 0 ]]; then
    log "All Helm tests passed"
  else
    log "Failed (exit code $exit_code)"
  fi
  exit "$exit_code"
}
trap cleanup EXIT

log "Creating k3d cluster '$CLUSTER_NAME' ($K3S_IMAGE)"
k3d cluster create "$CLUSTER_NAME" --image "$K3S_IMAGE" --agents 1 --wait \
  --kubeconfig-update-default=false --kubeconfig-switch-context=false
k3d kubeconfig get "$CLUSTER_NAME" > "$KUBECONFIG"
kubectl cluster-info

log "Importing images"
k3d image import -c "$CLUSTER_NAME" \
  "theodolite:$IMAGE_TAG" \
  "theodolite-slo-checker-generic:$IMAGE_TAG" \
  "theodolite-slo-checker-lag-trend:$IMAGE_TAG"

# Install chart and run tests

log "Installing Helm chart with $(basename "$VALUES_FILE")"
helm dependency update "$REPO_ROOT/helm"
helm install theodolite "$REPO_ROOT/helm" -f "$VALUES_FILE" --wait --timeout 15m \
  --set operator.image=theodolite \
  --set operator.imageTag="$IMAGE_TAG" \
  --set operator.imagePullPolicy=IfNotPresent \
  --set operator.sloChecker.generic.image=theodolite-slo-checker-generic \
  --set operator.sloChecker.generic.imageTag="$IMAGE_TAG" \
  --set operator.sloChecker.generic.imagePullPolicy=IfNotPresent \
  --set operator.sloChecker.lagTrend.image=theodolite-slo-checker-lag-trend \
  --set operator.sloChecker.lagTrend.imageTag="$IMAGE_TAG" \
  --set operator.sloChecker.lagTrend.imagePullPolicy=IfNotPresent
kubectl get pods --all-namespaces -o wide

log "Running Helm tests"
# Without --logs, as some test pods (e.g., Grafana's) are deleted right after succeeding
helm test theodolite --timeout 10m
