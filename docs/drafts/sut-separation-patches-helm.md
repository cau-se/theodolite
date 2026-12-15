# Design: Separate SUTs, parameterized patches, and Helm-deployed SUTs

**Status:** Draft for discussion\
**Scope:** Benchmark and Execution CRDs, a new SUT CRD, operator deployment logic

## Summary

This document proposes three related extensions of Theodolite's data model:

1. **Separate SUT resource with interfaces.** A Benchmark describes the test (load generator, load types, SLIs, SLOs) and an *interface*. A new SUT resource describes a system that implements this interface. An Execution references one Benchmark and one SUT.
2. **Parameterized patches.** A declarative, Kustomize-like patch mechanism with placeholders and expressions, in addition to the existing patchers.
3. **Helm resource set.** SUTs (and other resource sets) can be deployed from a Helm chart. Chart values can be set per experiment by patches.

All three changes are additive to `theodolite.rocks/v1beta2`. Existing Benchmarks and Executions stay valid, so no CRD storage migration is needed. Removing the old mechanisms can be decided later.

## Motivation

### Comparing SUTs requires duplicated benchmarks

To compare two SUTs, a benchmark designer has to write one Benchmark per SUT. These Benchmarks are mostly identical. For example, `uc1-kstreams` and `uc1-flink` (in `theodolite-benchmarks/definitions/`) contain the same load generator, load types, SLIs, and SLOs. Only `sut.resources` and `resourceTypes` differ. The same holds for all frameworks of all four stream processing benchmarks.

Besides the duplication, nothing guarantees that the duplicated parts stay identical. If they diverge, two SUTs are no longer compared under the same conditions.

### SUTs implement an implicit, unchecked interface

The SLI of `uc1` queries the Kafka consumer group `theodolite-uc1-application-0.0.1`:

```yaml
slis:
  - name: consumerLag
    provider: prometheus
    query: "sum by(consumergroup) (kafka_consumergroup_lag{consumergroup='theodolite-uc1-application-0.0.1'} >= 0)"
```

This only works because every uc1 implementation uses exactly this consumer group name. The same applies to topic names and the Kafka bootstrap address. This interface is not documented in the Benchmark and not checked by Theodolite. A SUT that uses another consumer group name produces no SLI data, and the experiment fails without pointing to the cause.

### Patchers are hard to extend

Patchers modify Kubernetes resources per experiment (e.g., set replicas to the resource value). Each kind of modification requires a dedicated patcher class in the operator (`ReplicaPatcher`, `EnvVarPatcher`, `ResourceLimitPatcher`, ...). Modifications without a patcher require a new operator release, or the generic `GenericResourcePatcher`, which only works for custom resources and only sets a single value.

Several patchers also embed computations, for example `NumSensorsLoadGeneratorReplicaPatcher` (replicas = ⌈load / loadGenMaxRecords⌉) or `ResourceLimitPatcher` (value × factor + format). These are not visible in the Benchmark and cannot be adjusted without code changes.

### SUTs are often distributed as Helm charts

Many systems that one may want to benchmark are distributed as Helm charts. Currently, their manifests have to be rendered and maintained manually as a ConfigMap or on the file system.

## Goals and non-goals

**Goals**

- Define the test once and run it against several SUTs.
- Make the contract between Benchmark and SUT explicit and check it before an experiment starts.
- Allow arbitrary per-experiment modifications of resources without new operator code.
- Deploy SUTs from Helm charts, including per-experiment chart values.
- Keep existing Benchmarks and Executions working.

**Non-goals**

- Verifying that a SUT *behaves* according to the interface. This remains the job of SLOs.
- Replacing Helm or Kustomize as general deployment tools.
- Removing patchers or the embedded `sut` field as part of this proposal.

## Proposal 1: Separate SUT resource and interfaces

### Resource model

| Resource | Owns | Example |
|---|---|---|
| **Benchmark** | infrastructure, load generator, load types, SLIs, SLOs, interface | `uc1` |
| **SUT** (new) | SUT resources, resource types, before/after actions, implemented interface | `uc1-kstreams`, `uc1-flink` |
| **Execution** | references a Benchmark and a SUT; load and resource values, SLO and config overrides | `benchmark: uc1`, `sut: uc1-flink` |

This split follows the existing structure: load types patch the load generator, which belongs to the test. Resource types patch the SUT, and they are SUT-specific already today (e.g., `ThreadsAndPodResources` for Kafka Streams vs. `TaskSlotsAndPodResources` for Flink).

### Example

Benchmark, defining the test and its interface:

```yaml
apiVersion: theodolite.rocks/v1beta2
kind: benchmark
metadata:
  name: uc1
spec:
  description: >-
    UC1 (Database Storage): The SUT reads power consumption records of sensors from the
    input topic, converts each record to another format (e.g., JSON), and writes it to a
    database. By default, records are written to the log instead of a real database,
    so that the benchmark does not mainly test the database's write capabilities.
  interface:
    name: uc1
    version: v1
    parameters:
      - name: consumerGroup
        description: Kafka consumer group used by the SUT to read the input topic.
      - name: inputTopic
        default: input
  loadGenerator:
    resources:
      - configMap:
          name: benchmark-resources-uc1-load-generator
  loadTypes:
    - typeName: NumSensors
      patchers: [ ... ]   # unchanged, or patches (see Proposal 2)
  slis:
    - name: consumerLag
      provider: prometheus
      query: "sum by(consumergroup) (kafka_consumergroup_lag{consumergroup='${sut.consumerGroup}'} >= 0)"
  slos:
    - name: lag trend
      sli: consumerLag
      externalSloChecker: http://localhost:80/evaluate-slope
      threshold: 2000
```

SUT, implementing the interface:

```yaml
apiVersion: theodolite.rocks/v1beta2
kind: sut
metadata:
  name: uc1-flink
spec:
  implements:
    name: uc1
    version: v1
    parameters:
      consumerGroup: theodolite-uc1-application-0.0.1
  resources:
    - configMap:
        name: benchmark-resources-uc1-flink
  resourceTypes:
    - typeName: Instances
      patchers: [ ... ]
  beforeActions: []
  afterActions: []
```

Execution, combining both:

```yaml
apiVersion: theodolite.rocks/v1beta2
kind: execution
metadata:
  name: uc1-flink-scalability
spec:
  benchmark: uc1
  sut: uc1-flink
  load:
    loadType: NumSensors
    loadValues: [25000, 50000, 75000]
  resources:
    resourceType: Instances   # resolved in the SUT
    resourceValues: [1, 2, 3]
  execution:
    strategy:
      name: LinearSearch
    duration: 300
    repetitions: 1
```

Comparing Kafka Streams and Flink means creating a second Execution with `sut: uc1-kstreams` and otherwise identical content.

### Interface parameters

The Benchmark declares parameters, optionally with defaults. The SUT provides values. Parameter values can be used with `${sut.<parameter>}` in:

- SLI queries and SLI/SLO provider configuration,
- load generator patches (e.g., the input topic the load generator writes to),
- patches of the SUT itself (e.g., to pass a topic name to the application).

### Validation

When an Execution is started, the operator checks:

1. The SUT's `implements.name` and `implements.version` match the Benchmark's `interface`.
2. Every parameter without a default has a value in the SUT.
3. The SUT sets no parameters that the interface does not declare.
4. The Execution's `resourceType` exists in the SUT.

If a check fails, the Execution goes to `Failed` with a message naming the problem. Additionally, an experiment should fail early with a clear message if an SLI query returns no data at all, which is today's silent failure mode.

### Compatibility

- `Benchmark.spec.sut` and `Benchmark.spec.resourceTypes` become optional. A Benchmark either embeds a SUT (as today) or declares an `interface`.
- `Execution.spec.sut` is optional. It is required if the Benchmark does not embed a SUT, and rejected if it does.
- The SUT is a new CRD (`suts.theodolite.rocks`), so existing CRDs only get optional fields.
- `Benchmark.spec.description` (new, optional) describes the test in prose.

## Proposal 2: Parameterized patches

### Patch types

Patches are listed next to patchers, in load types, resource types, and config overrides. Each patch targets a resource file (as patchers do) and optionally a single object in it (`kind`, `name`), for files containing several objects such as rendered Helm templates.

| Type | Purpose | Based on |
|---|---|---|
| `set` | Set one field, addressed by a field path with list selectors | Kustomize `replacements` field paths |
| `jsonPatch` | Arbitrary operations (add, replace, remove, ...) | RFC 6902 |
| `mergePatch` | Merge a partial object into the resource | RFC 7386 |
| `configMapFile` | Set a key in a YAML or properties file stored in a ConfigMap | existing `ConfigMap*Patcher`s |

Example (Flink resource type `TaskSlotsAndPodResources`, value = number of task slots):

```yaml
resourceTypes:
  - typeName: TaskSlotsAndPodResources
    patches:
      - resource: taskmanager-deployment.yaml
        set:
          fieldPath: spec.template.spec.containers.[name=taskmanager].resources.limits.cpu
          value: "${value * 1000}m"
      - resource: taskmanager-deployment.yaml
        set:
          fieldPath: spec.template.spec.containers.[name=taskmanager].resources.limits.memory
          value: "${value * 4}Gi"
      - resource: flink-configuration-configmap.yaml
        configMapFile:
          fileName: flink-conf.yaml
          key: taskmanager.numberOfTaskSlots
          value: "${value}"
```

### Values and expressions

- `${value}` is replaced by the experiment's load or resource value, or by the config override value.
- `${<expression>}` is evaluated with [exp4j](https://www.objecthunter.net/exp4j/), which the operator already uses for `thresholdFromExpression`. Available variables: `value` (if numeric) and the interface parameters (`sut.<name>`, if numeric). Functions such as `ceil`, `floor`, and `pow` are available.
- Types: the result keeps the type of the value it replaces (e.g., `spec.replicas` stays a number, an env variable value stays a string). For fields that do not exist yet, the result is inserted as a string unless `type` (`string`, `integer`, `number`, `boolean`) is set, as in the existing `GenericResourcePatcher`.

### Missing fields

`set` creates missing fields, like the existing patchers do (e.g., `EnvVarPatcher` adds an env variable that is not defined yet). A list selector such as `env.[name=NUM_SENSORS]` that matches no element appends a new element `{name: NUM_SENSORS}`. With `create: false`, a missing field is an error instead.

### Coverage of existing patchers

| Patcher | Patch equivalent |
|---|---|
| `ReplicaPatcher` | `set` `spec.replicas` |
| `EnvVarPatcher` | `set` `spec.template.spec.containers.[name=c].env.[name=V].value` |
| `ImagePatcher`, `LabelPatcher`, `MatchLabelPatcher`, `TemplateLabelPatcher`, `ServiceSelectorPatcher`, `SchedulerNamePatcher`, `NamePatcher` | `set` on the respective field |
| `NodeSelectorPatcher` | `jsonPatch` `replace` on `/spec/template/spec/nodeSelector` (see below) |
| `VolumesConfigMapPatcher` | `set` with a nested selector `volumes.[configMap.name=x].configMap.name` (see below) |
| `ResourceLimitPatcher`, `ResourceRequestPatcher` | `set` with expression, e.g., `"${value * 1000}m"` |
| `NumSensorsLoadGeneratorReplicaPatcher` | `set` `spec.replicas` to `"${ceil(value / 150000)}"` |
| `NumNestedGroupsLoadGeneratorReplicaPatcher` | `set` `spec.replicas` to `"${ceil(pow(4, value) / 150000)}"` |
| `DataVolumeLoadGeneratorReplicaPatcher` | two `set`s: replicas `"${ceil(value / max)}"`, env `"${floor(value / ceil(value / max))}"` |
| `ConfigMapYamlPatcher`, `ConfigMapPropertiesPatcher` | `configMapFile` |
| `GenericResourcePatcher` | `set` or `jsonPatch` |
| `DecoratingPatcher` (properties `prefix`, `suffix`, `factor` of `EnvVarPatcher`, `ConfigMapYamlPatcher`, `ConfigMapPropertiesPatcher`, `GenericResourcePatcher`) | part of the value: `"<prefix>${value * <factor>}<suffix>"`, e.g., `"${value * 4}Gb"` |

`DecoratingPatcher` is not a patcher type of its own, but wraps the listed patchers. It ignores `factor` if the value is not an integer and passes the value on unchanged. An expression on a non-numeric value cannot be evaluated, so a patch should fail with a clear error instead. For non-numeric values, `"<prefix>${value}<suffix>"` behaves like `DecoratingPatcher` without `factor`. As exp4j computes with floating-point numbers, integral results have to be inserted without decimal places (e.g., `8` instead of `8.0`), as `factor` produces them today.

**Patchers that remain needed.** exp4j only computes values. Where a value goes is defined by the patch type, so the question is which patchers the patch types cannot replace:

- `ConfigMapYamlPatcher` and `ConfigMapPropertiesPatcher` edit a YAML or `.properties` file stored as text inside a ConfigMap. Field paths and JSON patches can only replace this text as a whole. Their logic therefore stays in the operator, as the `configMapFile` patch type, including the type detection of `ConfigMapYamlPatcher` (number, boolean, or string).
- `VolumesConfigMapPatcher` selects a volume by the name of the ConfigMap it mounts (`volumes[].configMap.name`), not by the volume's own name. Kustomize-style selectors only match direct fields such as `[name=x]`. Replacing it requires nested selectors (`[configMap.name=x]`), or a `jsonPatch` with a list index, which breaks if the order of volumes changes.
- `NodeSelectorPatcher` replaces the entire `nodeSelector` with a single entry, while a `set` on `nodeSelector.<label>` adds an entry and keeps existing ones. An exact replacement is a `jsonPatch` `replace` of the whole map. Node label keys usually contain `/` and `.` (e.g., `kubernetes.io/hostname`), so field paths need a defined escaping rule for keys.

All other patchers can be replaced by `set` patches. Two things are lost nevertheless: most patchers handle Deployments, StatefulSets, and Pods with the same configuration, whereas a field path is specific to one kind (`spec.template.spec...` vs. `spec...`). And the operator itself uses `LabelPatcher` to label all resources of an Execution (`ConfigOverrideModifier`), which would become an internal `set` on `metadata.labels.<name>`.

### Implementation notes

- JSON Patch: the fabric8 client already depends on `io.fabric8:zjsonpatch`.
- JSON Merge Patch is straightforward to implement on the Jackson tree.
- Strategic merge patches are not proposed, as they require the schema of each resource type to merge lists. `set` with list selectors covers the common case (containers and env variables by name).
- Kustomize itself is not used: Kustomize overlays have no inputs or computations, so Theodolite would have to generate a kustomization per experiment and call an external binary, and it still could not compute values or edit files inside ConfigMaps.

## Proposal 3: Helm resource set

### Definition

A new resource set type `helm`, usable wherever resource sets are used (SUT, load generator, infrastructure):

```yaml
resources:
  - helm:
      name: kafka-app            # identifies this resource set in patches
      chart: my-app
      repository: https://charts.example.com   # or oci://..., or a path (see below)
      version: 1.2.3
      values:
        replicaCount: 1
        image:
          tag: 2.0.0
```

Chart sources:

- HTTP(S) chart repository (`repository` + `chart` + `version`),
- OCI registry (`chart: oci://registry/path/chart` + `version`),
- file system path in the operator container (`path`), like the existing `fileSystem` resource set.

### Deployment mechanism

The chart is rendered with `helm template` and the resulting manifests go through the existing pipeline: patches/patchers, rollout (including waiting for readiness), and teardown in reverse order. Each rendered manifest is identified by its template path, taken from the `# Source:` comment Helm adds (e.g., `my-app/templates/deployment.yaml`), so existing patchers and patches can target it.

Alternative considered: installing a Helm release per experiment (`helm install`/`helm uninstall`). This would support Helm hooks and release tracking, but resources could only be changed through chart values, and rollout and teardown would follow a separate path in the operator. Rendering keeps one deployment path and keeps all patch mechanisms available.

### Per-experiment chart values

A patch can target chart values instead of a rendered manifest. Values patches are applied before rendering, manifest patches afterwards:

```yaml
resourceTypes:
  - typeName: Instances
    patches:
      - helmValues: kafka-app       # name of the helm resource set
        set:
          fieldPath: replicaCount
          value: "${value}"
```

This requires rendering per experiment (in `KubernetesBenchmarkDeploymentBuilder.buildDeployment`) instead of when loading resource sets.

### Runtime

The operator image includes the `helm` binary and calls `helm template` as a subprocess. Alternatives such as Java bindings to Helm (helm-java) need native libraries, which complicate the GraalVM native build. Rendered charts can be cached per (chart, version, values) within an Execution.

### Limitations

- Helm hooks are rendered as plain resources (or skipped, see open questions) and do not run in hook order.
- CRDs from the chart's `crds/` directory are not installed. They belong in the infrastructure or must be installed beforehand.
- Templates using `lookup` see no cluster state when rendered with `helm template`.
- Resources are rendered into the operator's namespace.

## Compatibility and migration

- All changes add optional fields or new resource types to `theodolite.rocks/v1beta2`. Existing Benchmarks, Executions, and patchers keep working, and no CRD storage version changes.
- Deprecating the embedded `sut` and patchers, and removing them in a later API version, is left for a separate decision.

## Implementation plan

Each step is a separate pull request with tests and documentation:

1. **SUT CRD and interfaces:** new CRD, `Execution.spec.sut`, interface validation, `${sut.<parameter>}` in SLIs, SUT readiness in the reconcilers, migrated `uc1` as an example.
2. **Parameterized patches:** `set`, `jsonPatch`, `mergePatch`, `configMapFile`, expressions, use in load types, resource types, and config overrides.
3. **Helm resource set:** `helm` binary in the operator image, rendering, chart sources, values patches, Helm-deployed example SUT.
4. **Migration of shipped benchmarks** to Benchmarks plus SUTs using patches.

## Open questions

1. Naming of the new kind and CRD: `sut` / `suts.theodolite.rocks`, or `systemUnderTest`?
2. Should interfaces be separate resources that several Benchmarks can share, instead of being part of a Benchmark?
3. Should interfaces also be able to require resources, e.g., a Service with a given name and port?
4. Should an Execution be able to override interface parameter values?
5. Should Helm hooks be skipped (`--no-hooks`) or rendered as plain resources?
6. How should credentials for private chart repositories be provided (e.g., a Secret reference)?
7. Is the `${...}` syntax unambiguous enough in all places it is used (SLI queries, patch values)?
8. Where should resources go that belong to the interface but have the lifecycle of the SUT, such as the Kafka input topic of uc1? Options: keep them in each SUT, or let the Benchmark define resources that are deployed before the SUT in each experiment.
