---
name: renovate-review
description: Review a Renovate update or a change under kubernetes/ or talos/ in this Flux GitOps repository. Covers the rendered change with flate, registry reads with crane, upstream breaking changes, and the upgrades that need extra care.
---

# Review a change in this repository

Flux deploys `main` shortly after a merge. Judge the rendered resources, not only the diff.

## 1. Render it

Charts are inline: `spec.chart.spec.url` and `ref.tag` in `helmrelease.yaml`. OCI charts are pinned by tag; do not flag a missing digest on them.

```
flate build hr <name> --path kubernetes/apps/<namespace>/<app> --no-progress
```

If a dependency in another namespace blocks the render, use the whole tree:

```
flate build hr <name> -n <namespace> --path kubernetes/apps --no-progress
```

A failure caused by the change is a finding. A source that could not be fetched is unverified evidence, not a finding.

## 2. Check upstream

- Read the release notes of every version in the jump, not only the last one.
- For a chart, compare `appVersion` with `crane config <chart>:<version>` and read the application's notes when it moves.
- For a digest-only update, read `created` and the `org.opencontainers.image.*` labels with `crane config --platform linux/amd64 <image>@<digest>`. Keep that review short.
- Name images that a chart moves without appearing in the diff.
- Both nodes are `linux/amd64`; a tag without that platform is a finding.

## 3. Check what uses it here

Search the repository for consumers of anything removed or renamed: selectors, CiliumNetworkPolicies, HTTPRoutes, alerts, dashboards, `dependsOn`, `healthChecks` and `kubernetes/components/`.

## 4. Take extra care with

- **PostgreSQL** (`kubernetes/apps/database/postgres`): one shared cluster. A major upgrade needs a new `serverName` in the same change, and a `vchord` image built for that major.
- **Talos and Kubernetes**: tuppr runs the upgrades from `kubernetes/apps/system-upgrade/tuppr/upgrade/`. Check the pairing against the Talos support matrix.
- **Cilium, Envoy Gateway, external-secrets, miroir, kopiur**: check CRD changes, one-way migrations and data safety.
- **Renovate**: a package with `automerge` in `renovate.json` merges without another look.

## 5. Report

A finding names the changed line, the affected consumer, the failure and the evidence. A breaking change that nothing here uses is one line. Say what you could not verify; never invent a render or a release note.
