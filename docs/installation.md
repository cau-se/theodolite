---
title: Installation
has_children: false
nav_order: 3
---

# Installing Theodolite

The easiest option to install Theodolite is using [Helm](https://helm.sh).
To install Theodolite with all its dependencies run:

```sh
helm repo add theodolite https://www.theodolite.rocks
helm repo update
helm install theodolite theodolite/theodolite
```

## Installation Options

As usual, the installation via Helm can be configured by passing a values YAML file:

```sh
helm install theodolite theodolite/theodolite --values <your-config.yaml>
```

For this purpose the [default values file](https://github.com/cau-se/theodolite/blob/main/helm/values.yaml) can serve as a template for your custom configuration.

### Minimal setup

For Kubernetes clusters with limited resources such as on local developer installations, we provide a [minimal values file](https://github.com/cau-se/theodolite/blob/main/helm/preconfigs/minimal.yaml).

### Installation without Kafka

Per default, Theodolite sets up a Kafka cluster. For benchmarking scenarios where Kafka is not needed, you can disable all Kafka-related parts using a [*Kafka-less* values file](https://github.com/cau-se/theodolite/blob/main/helm/preconfigs/kafka-less.yaml).

### Persisting results

To store the results of benchmark executions in a [PersistentVolume](https://kubernetes.io/docs/concepts/storage/persistent-volumes), `operator.resultsVolume.persistent.enabled` has to be set to `true`. This requires that either a statically provisioned PersistentVolume is available or a dynamic provisioner exists (which is the case for many Kubernetes installations). If required, you can select a storage class with `operator.resultsVolume.persistent.storageClassName`.
You can also use an existing PersistentVolumeClaim by setting `operator.resultsVolume.persistent.existingClaim`.
If persistence is not enabled, all results will be gone upon pod termination.

### Exposing Grafana

Per default, Theodolite exposes a Grafana instance as NodePort at port `31199`. This can configured by setting `kube-prometheus-stack.grafana.service.nodePort`.

### Additional Kubernetes cluster metrics

As long as you have sufficient permissions on your cluster, you can integrate additional Kubernetes metrics into Prometheus. This involes enabling some exporters, additional Grafana dashboards and additional permissions. We provide a [values file for enabling extended metrics](https://github.com/cau-se/theodolite/blob/main/helm/preconfigs/extended-metrics.yaml).

See the [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack) for more details on configuring the individual exporters.

### Random scheduler

Installation of the random scheduler can be enabled via `randomScheduler.enabled`. Please note that the random scheduler is not required, but has to be installed if benchmark executions should use random scheduling.

<!-- **TODO:** link-->

### Multiple installations in the same cluster

In cases, where you need to install multiple Theodolite instances, it's best to use dedicated namespaces.
Make sure to [expose Grafana on different ports](#exposing-grafana) for each installation.
Installing [additional cluster-level metrics](#additional-kubernetes-cluster-metrics) multiple times in the same cluster does not work.

*Note that for meaningful results, usually only one benchmark should be executed at a time.*


## Test the Installation

You can test the installation with:

```sh
helm test theodolite
```


## Upgrade Theodolite

Helm does not upgrade custom resource definitions (CRDs) of already installed charts. Before upgrading Theodolite with `helm upgrade`, apply the CRDs of the new chart version, which include the CRDs of Theodolite and of its dependencies such as the Prometheus operator:

```sh
helm show crds theodolite/theodolite --version <new-version> \
  | awk '/^apiVersion:/{print "---"}1' \
  | kubectl apply --server-side --force-conflicts -f -
```

The `awk` command separates the individual CRDs, which `helm show crds` does not reliably do. `--force-conflicts` is required as these CRDs were initially created by Helm. Afterwards, upgrade the chart as usual:

```sh
helm upgrade theodolite theodolite/theodolite --version <new-version>
```

### Upgrade from Theodolite 0.10 or earlier

Theodolite 0.11 replaces the API version of the Benchmark and Execution CRDs (`theodolite.rocks/v1beta1` in Theodolite 0.8 to 0.10) with `theodolite.rocks/v1beta2`, which has a different schema. Kubernetes does not allow removing an API version from a CRD that has been used to store resources, so applying the new CRDs fails with an error like:

```
status.storedVersions[0]: Invalid value: "v1beta1": missing from spec.versions
```

Instead, back up your Benchmarks and Executions and delete the Theodolite CRDs, which also deletes all Benchmarks and Executions:

```sh
kubectl get benchmarks,executions --all-namespaces -o yaml > theodolite-backup.yaml
kubectl delete crd executions.theodolite.rocks benchmarks.theodolite.rocks
```

Then, upgrade as described above. Afterwards, recreate your Benchmarks and Executions in the `v1beta2` format (see [Creating a Benchmark](creating-a-benchmark) and [Creating an Execution](creating-an-execution)).

## Uninstall Theodolite

The Theodolite Helm chart can easily be removed with:

```sh
helm uninstall theodolite
```

Helm does not remove any CRDs created by this chart. You can remove them manually with:

```sh
# CRDs for Theodolite
kubectl delete crd executions.theodolite.rocks
kubectl delete crd benchmarks.theodolite.rocks
# CRDs for Prometheus operator (see https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack#uninstall-chart)
kubectl delete crd alertmanagerconfigs.monitoring.coreos.com
kubectl delete crd alertmanagers.monitoring.coreos.com
kubectl delete crd podmonitors.monitoring.coreos.com
kubectl delete crd probes.monitoring.coreos.com
kubectl delete crd prometheusagents.monitoring.coreos.com
kubectl delete crd prometheuses.monitoring.coreos.com
kubectl delete crd prometheusrules.monitoring.coreos.com
kubectl delete crd scrapeconfigs.monitoring.coreos.com
kubectl delete crd servicemonitors.monitoring.coreos.com
kubectl delete crd thanosrulers.monitoring.coreos.com
# CRDs for Strimzi
kubectl delete crd kafkabridges.kafka.strimzi.io
kubectl delete crd kafkaconnectors.kafka.strimzi.io
kubectl delete crd kafkaconnects.kafka.strimzi.io
kubectl delete crd kafkamirrormaker2s.kafka.strimzi.io
kubectl delete crd kafkamirrormakers.kafka.strimzi.io
kubectl delete crd kafkanodepools.kafka.strimzi.io
kubectl delete crd kafkarebalances.kafka.strimzi.io
kubectl delete crd kafkas.kafka.strimzi.io
kubectl delete crd kafkatopics.kafka.strimzi.io
kubectl delete crd kafkausers.kafka.strimzi.io
kubectl delete crd strimzipodsets.core.strimzi.io
```
