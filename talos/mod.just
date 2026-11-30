set quiet
set working-directory := '..'
set script-interpreter := ['bash', '-euo', 'pipefail']
set shell := ['bash', '-euo', 'pipefail', '-c']

# Requires `op` authenticated (vals resolves ref+op:// in secrets.yaml).
cluster := source_directory() / "cluster.yaml"
upgrades := "kubernetes/apps/system-upgrade/tuppr/upgrade"

[private]
default:
    just -l talos

[doc('List all nodes and their live state')]
nodes:
    talosctl -n "$(yq -r '[.nodes[].host] | join(",")' "{{ cluster }}")" get machinestatus

[doc('Render machine configs for all nodes to a directory')]
[script]
render out="/tmp/talos-render":
    mkdir -p "{{ out }}"
    for node in $(yq -r '.nodes[].host' "{{ cluster }}"); do
        just talos render-config "$node" > "{{ out }}/$node.yaml"
    done
    just log info "Rendered machine configs" "out" "{{ out }}"

[doc('Show the pending config diff against the live cluster (dry-run, applies nothing)')]
[script]
diff:
    for node in $(yq -r '.nodes[].host' "{{ cluster }}"); do
        talosctl -n "$node" apply-config --dry-run -f <(just talos render-config "$node")
    done

[confirm('Apply Talos config to ' + node + ' [y|N] ?')]
[doc('Apply Talos config to a node (extra flags pass through, e.g. --mode=no-reboot)')]
[script]
apply-node node *args: _upgrades-complete
    talosctl -n "{{ node }}" apply-config -f <(just talos render-config "{{ node }}") {{ args }}

[confirm('Apply Talos config to all nodes [y|N] ?')]
[doc('Apply Talos config to all nodes, one at a time (extra flags pass through, e.g. --mode=no-reboot)')]
[script]
apply-all *args: _upgrades-complete
    for node in $(yq -r '.nodes[].host' "{{ cluster }}"); do
        talosctl -n "$node" apply-config -f <(just talos render-config "$node") {{ args }}
    done

[private]
[script]
_upgrades-complete:
    context="admin@$(yq -r '.name' "{{ cluster }}")"
    for resource in kubernetesupgrade/kubernetes talosupgrade/talos; do
        kubectl --context "$context" wait --for=jsonpath='{.status.phase}'=Completed "$resource" --timeout=1s
    done
    kubernetes_version="$(yq -r '.spec.kubernetes.version' "{{ upgrades }}/kubeupgrade.yaml")"
    talos_version="$(yq -r '.spec.talos.version' "{{ upgrades }}/talosupgrade.yaml")"
    kubectl --context "$context" get nodes -o json | jq -e --arg kubernetes "$kubernetes_version" --arg talos "Talos ($talos_version)" \
        'all(.items[]; .status.nodeInfo.kubeletVersion == $kubernetes and .status.nodeInfo.osImage == $talos)' >/dev/null || {
        echo 'Let tuppr finish the configured upgrades before applying Talos config.' >&2
        exit 1
    }

[confirm('Reboot node ' + node + ' [y|N] ?')]
[doc('Reboot a node')]
reboot-node node:
    talosctl -n {{ node }} reboot -m powercycle

# Generated base for the node's role, then patches in order: all/, <role>/, node/<host>/.
# *.yaml.j2 patches are rendered with minijinja first.
[doc('Render Talos config for a node and print it')]
[script]
render-config node secrets="talos/secrets.yaml":
    role="$(yq -e '.nodes[] | select(.host == "{{ node }}") | .role' "{{ cluster }}")"
    talos_version="$(yq -e '.spec.talos.version' "{{ upgrades }}/talosupgrade.yaml")"
    kubernetes_version="$(yq -e '.spec.kubernetes.version' "{{ upgrades }}/kubeupgrade.yaml")"
    vars=(
        -D "node={{ node }}"
        -D "schematic=$(just talos schematic-id)"
        -D "talos_version=$talos_version"
        -D "kubernetes_version=$kubernetes_version"
    )
    patches=()
    for file in talos/all/* "talos/$role"/* "talos/node/{{ node }}"/*; do
        case "$file" in
            *.yaml) patches+=(-p "@$file") ;;
            *.yaml.j2) patches+=(-p "$(minijinja-cli "$file" "${vars[@]}")") ;;
        esac
    done
    talosctl gen config "$(yq -e '.name' "{{ cluster }}")" "$(yq -e '.endpoint' "{{ cluster }}")" \
        --with-secrets <(vals eval -f "{{ secrets }}") \
        --talos-version "$(yq -e '.contract' "{{ cluster }}")" \
        --kubernetes-version "$kubernetes_version" \
        --output-types "${role/control-plane/controlplane}" \
        --with-docs=false --with-examples=false -o - |
        talosctl machineconfig patch /dev/stdin "${patches[@]}"

[doc('Validate every rendered node config against throwaway secrets (no 1Password needed)')]
[script]
validate:
    secrets="$(mktemp)"
    trap 'rm -f "$secrets"' EXIT
    talosctl gen secrets --force -o "$secrets"
    for node in $(yq -r '.nodes[].host' "{{ cluster }}"); do
        just talos render-config "$node" "$secrets" | talosctl validate --strict --mode metal --config /dev/stdin
    done

[doc('Write talosconfig to the repository root')]
[script]
talosconfig:
    talosctl gen config "$(yq -e '.name' "{{ cluster }}")" "$(yq -e '.endpoint' "{{ cluster }}")" \
        --with-secrets <(vals eval -f talos/secrets.yaml) \
        --output-types talosconfig --force -o talosconfig
    talosctl --talosconfig talosconfig config endpoint $(yq -r '.nodes[] | select(.role == "control-plane") | .host' "{{ cluster }}")
    talosctl --talosconfig talosconfig config node $(yq -r '.nodes[].host' "{{ cluster }}")

[doc('Write talosconfig and kubeconfig to the repository root')]
[script]
credentials: talosconfig
    talosctl --talosconfig talosconfig -n "$(yq -r '[.nodes[] | select(.role == "control-plane") | .host][0]' "{{ cluster }}")" \
        kubeconfig --merge=false --force kubeconfig

[doc('Fetch kubeconfig and talosconfig, then restart controllers (use after a Talos apply)')]
[script]
kubeconfig: credentials
    namespaces=(kube-system observability cert-manager security flux-system cnpg-system volsync-system)
    for ns in "${namespaces[@]}"; do
        if kubectl get ns "$ns" >/dev/null 2>&1; then
            kubectl rollout restart -n "$ns" deploy ds
        fi
    done

[confirm('Reset node ' + node + ' [y|N] ?')]
[doc('Reset a node (lazy-detaches NFS first so a dying in-cluster NFS server cannot wedge the unmount)')]
[script]
reset-node node *args:
    # normandie (the NFS server) runs in-cluster, so it dies mid-reset; hard NFS
    # mounts would then hang the unmount forever. Lazy force-detach NFS on the node
    # first via a privileged nsenter pod. Best-effort — skipped if the API is gone.
    overrides="$(jq -n --arg node "{{ node }}" \
        '{spec:{nodeName:$node,hostPID:true,hostNetwork:true,tolerations:[{operator:"Exists"}],containers:[{name:"u",image:"alpine:3.21",securityContext:{privileged:true},command:["nsenter","-t","1","-m","-u","-i","-n","--","sh","-c","umount -f -l -a -t nfs,nfs4 || true"]}]}}')"
    kubectl run "nfs-detach-{{ node }}" --restart=Never --image=alpine:3.21 --overrides="$overrides" >/dev/null 2>&1 || true
    kubectl wait --for=jsonpath='{.status.phase}'=Succeeded "pod/nfs-detach-{{ node }}" --timeout=30s >/dev/null 2>&1 || true
    kubectl delete pod "nfs-detach-{{ node }}" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    talosctl -n "{{ node }}" reset --system-labels-to-wipe STATE --system-labels-to-wipe EPHEMERAL --graceful=false {{ args }}

[confirm('Shutdown node ' + node + ' [y|N] ?')]
[doc('Shutdown a node')]
shutdown-node node *args:
    talosctl -n "{{ node }}" shutdown --force {{ args }}

[doc('Print the resolved schematic ID')]
schematic-id:
    curl -sfX POST --data-binary @talos/schematic.yaml https://factory.talos.dev/schematics | jq -r '.id'

[doc('Download Talos machine image')]
[script]
download-image version:
    schematic="$(just talos schematic-id)"
    gum spin --title "Downloading Talos {{ version }} ..." -- \
    curl -sfL --remove-on-error --retry 5 --retry-delay 5 --retry-all-errors \
        -o "{{ source_directory() }}/talos-{{ version }}-${schematic:0:8}.iso" \
        "https://factory.talos.dev/image/${schematic}/{{ version }}/metal-amd64.iso"
    just log info "Downloaded Talos" version "{{ version }}" schematic "${schematic}"

[confirm('Create ZFS pool data-pool on ' + node + ' using ' + disk + ' — this WIPES the disk [y|N] ?')]
[doc('Create the OpenEBS ZFS pool on a node (wipes the target disk)')]
[script]
zpool-create node disk:
    # Talos has no shell on the host; exec the extension's zpool binary directly via nsenter
    overrides="$(jq -n --arg node "{{ node }}" --arg disk "{{ disk }}" \
        '{spec:{nodeName:$node,hostNetwork:true,hostPID:true,containers:[{name:"zpool",image:"alpine:3.21",securityContext:{privileged:true},command:["nsenter","-t","1","-m","-u","-i","-n","--","/usr/local/sbin/zpool","create","-f","-m","none","-o","ashift=12","-O","compression=zstd","-O","atime=off","-O","xattr=sa","data-pool",$disk]}]}}')"
    kubectl run "zpool-create-{{ node }}" --restart=Never --image=alpine:3.21 --overrides="$overrides"
    kubectl wait --for=jsonpath='{.status.phase}'=Succeeded "pod/zpool-create-{{ node }}" --timeout=120s
    kubectl logs "zpool-create-{{ node }}"
    kubectl delete pod "zpool-create-{{ node }}"
    just talos zpool-status "{{ node }}"

[doc('Show ZFS pool status on a node')]
[script]
zpool-status node:
    overrides="$(jq -n --arg node "{{ node }}" \
        '{spec:{nodeName:$node,hostNetwork:true,hostPID:true,containers:[{name:"zpool",image:"alpine:3.21",securityContext:{privileged:true},command:["nsenter","-t","1","-m","-u","-i","-n","--","/usr/local/sbin/zpool","status"]}]}}')"
    kubectl run "zpool-status-{{ node }}" --restart=Never --image=alpine:3.21 --overrides="$overrides"
    kubectl wait --for=jsonpath='{.status.phase}'=Succeeded "pod/zpool-status-{{ node }}" --timeout=120s
    kubectl logs "zpool-status-{{ node }}"
    kubectl delete pod "zpool-status-{{ node }}"

[confirm('Destroy ZFS pool data-pool on ' + node + ' — THIS IRREVERSIBLY DESTROYS ALL POOL DATA [y|N] ?')]
[doc('Destroy the OpenEBS ZFS pool on a node (irreversible)')]
[script]
zpool-destroy node:
    overrides="$(jq -n --arg node "{{ node }}" \
        '{spec:{nodeName:$node,hostNetwork:true,hostPID:true,containers:[{name:"zpool",image:"alpine:3.21",securityContext:{privileged:true},command:["nsenter","-t","1","-m","-u","-i","-n","--","/usr/local/sbin/zpool","destroy","-f","data-pool"]}]}}')"
    kubectl run "zpool-destroy-{{ node }}" --restart=Never --image=alpine:3.21 --overrides="$overrides"
    kubectl wait --for=jsonpath='{.status.phase}'=Succeeded "pod/zpool-destroy-{{ node }}" --timeout=120s
    kubectl logs "zpool-destroy-{{ node }}"
    kubectl delete pod "zpool-destroy-{{ node }}"
