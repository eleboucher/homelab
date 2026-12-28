# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

GitOps-managed Kubernetes homelab running a media server stack (Jellyfin, Sonarr, Radarr, etc.), home automation, and observability infrastructure. Two-node cluster using Talos Linux with Flux CD for GitOps.

**Stack:** Talos Linux → Kubernetes v1.38 → Flux CD → Helm/Kustomize

## Common Commands

Tools come from the dev shell in `flake.nix`, locked by `flake.lock`. Run `direnv allow` once to load them automatically, or use `nix develop`. `nix flake update` bumps the nixpkgs tools.

All commands use `just` (task runner). Run `just -l` to list available commands.

### Bootstrap (initial cluster setup)

```bash
just bootstrap cluster        # Run full bootstrap end-to-end
just bootstrap apply          # Apply config to maintenance-mode nodes + bootstrap etcd
just bootstrap credentials    # Generate talosconfig + kubeconfig
just bootstrap base           # Wait for nodes, apply bootstrap kustomize + CRDs
just bootstrap apps           # Sync Helmfile apps
```

### Kubernetes Operations

```bash
just kube apply-ks <ns> <ks>  # Apply local Flux Kustomization
just kube delete-ks <ns> <ks> # Delete local Flux Kustomization
just kube sync <resource>     # Sync a Flux resource (hr|ks|gitrepo|ocirepo|es); optionally pass <ns> <name>
just kube node-shell <node>   # Shell into node
just kube browse-pvc <ns> <claim>  # Browse PVC contents
just kube prune-pods          # Clean up failed/pending/succeeded pods
just kube view-secret <ns> <secret>  # View decoded secret
```

### Talos Management

Talos config is rendered with `talosctl gen config` + `talosctl machineconfig patch`; recipes wrap it.

```bash
just talos nodes              # List nodes and their live state
just talos diff               # Pending config diff vs live cluster (apply-config --dry-run)
just talos render [out]       # Render all machine configs to a directory
just talos render-config <node>   # Render and print one node's machine config
just talos apply-node <node>  # Apply Talos config to a node
just talos apply-all         # Apply Talos config to all nodes, one at a time
just talos reboot-node <node>     # Reboot node
just talos reset-node <node>      # Reset node (wipe)
just talos shutdown-node <node>   # Shutdown node
just talos kubeconfig         # Fetch kubeconfig + talosconfig, restart controllers
just talos credentials        # Write talosconfig + kubeconfig only
just talos schematic-id       # Print the resolved Talos Factory schematic ID
just talos download-image <ver>   # Download Talos ISO
```

## Architecture

```
kubernetes/
├── apps/                    # Application deployments by category
│   ├── automation/          # Renovate operator
│   ├── cert-manager/        # TLS certificates
│   ├── database/            # CloudNative PostgreSQL
│   ├── downloads/           # qBittorrent, SABnzbd, Autobrr
│   ├── flux-system/         # Flux controllers
│   ├── kube-system/         # Cilium, CoreDNS,  metrics
│   ├── media/               # Jellyfin, Sonarr, Radarr, Bazarr, Prowlarr
│   ├── observability/          # Prometheus, Grafana, VictoriaLogs
│   ├── network/             # Envoy Gateway, External DNS, Cloudflared
│   └── security/            # External Secrets
└── components/              # Reusable Kustomize components
    ├── cnpg/                # CloudNative PG patches
    └── nfs-media/           # NFS media mount patches

FluxInstance (flux-system/flux-instance) syncs kubernetes/apps directly and
injects Kustomization/HelmRelease defaults via kustomize patches.

bootstrap/
├── helmfile/                # Helmfile for CRDs and core apps
├── kustomize/               # Bootstrap manifests (namespaces, secrets) applied before Flux

talos/                       # Talos cluster config
├── cluster.yaml              # Cluster identity (name, endpoint, config contract) + node list
├── secrets.yaml              # Talos PKI bundle (ref+op:// → 1Password, vals-resolved)
├── schematic.yaml            # Talos Factory schematic (extensions, kernel args)
├── all/                      # Patches applied to every node
├── control-plane/            # Patches applied to control-plane nodes
├── worker/                   # Patches applied to worker nodes
└── node/<host>/              # Per-node patches (paris, kharkiv)
```

## Key Patterns

**App Structure:** Each app in `kubernetes/apps/` typically has:

- `kustomization.yaml` - Kustomize config
- `ks.yaml` - Flux Kustomization CRD
- `helmrelease.yaml` - Helm release config; the chart is an inline OCI source (`spec.chart.kind: OCIRepository` with `spec.chart.spec.url` and `ref.tag`), no separate `ocirepository.yaml`
- `externalsecret.yaml` - External Secret config (if needed)

**Secrets:** Use 1Password + External Secrets for all secrets. Store credentials in 1Password vault, sync to Kubernetes with External Secrets.

**Talos config:** `talos/cluster.yaml` declares the cluster + nodes. `just talos render-config <node>` generates the base for the node's role with `talosctl gen config` (pinned to the `contract` in `cluster.yaml`), then applies the strategic-merge patches under `all/`, `control-plane/`, `worker/`, `node/<host>/` in that order. `*.yaml.j2` patches are rendered with minijinja first (`node`, `schematic`, `talos_version`, `kubernetes_version`). PKI lives in `talos/secrets.yaml` as `ref+op://` references resolved via `vals`/1Password at render time, so `op` must be authenticated. Preview changes with `just talos diff` before `just talos apply-node <node>`.

**Upgrades:** tuppr manages Talos and all Kubernetes components, including kubelet. Change versions only in `kubernetes/apps/system-upgrade/tuppr/upgrade/{talosupgrade,kubeupgrade}.yaml`; the render reads the installer and kubelet versions from those manifests. `just talos apply-node` requires completed upgrades and matching node versions so a config apply cannot bypass tuppr's upgrade sequence.

**GitOps Flow:** Push to repo → Flux detects changes → Reconciles cluster state

## Validation

Pre-commit hooks enforce:

- YAML schema validation (kubeconform)
- YAML linting and formatting

## YAML Sorting Rules

### General Rules (all YAML files)

Default: Sort all fields alphabetically unless overridden below.

**Kubernetes resource ordering:**

1. `apiVersion`
2. `kind`
3. `metadata`
4. `spec`

**Metadata section ordering:**

1. `name`
2. `namespace`
3. `annotations`
4. `labels`

### HelmRelease Files (app-template based)

Applies to HelmReleases using `oci://ghcr.io/bjw-s-labs/helm/app-template` (identified by `spec.chart.spec.url`).

**`enabled` field:** Always first within its section.

**`spec` section ordering:**

1. `chartRef`
2. `interval`
3. `dependsOn`
4. `install`
5. `upgrade`
6. `values`

**`spec.values` ordering:**

1. `defaultPodOptions`
2. Other fields alphabetically

**`spec.values.controllers.*` ordering:**

1. `pod`
2. Other fields alphabetically
3. `initContainers`
4. `containers`

**`spec.values.controllers.*.containers.*` ordering:**

1. `image`
2. Other fields alphabetically

**`resources` sections ordering:**

1. `requests`
2. `limits`

**`spec.values.service.*` ordering:**

1. `type`
2. Other fields alphabetically

**`persistence.*` ordering:**

1. `type`
2. Other fields alphabetically
3. `globalMounts`
4. `advancedMounts`
