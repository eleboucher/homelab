import * as unifi from "@pulumi/unifi";
import { lan } from "./network";

new unifi.Nat("lb_hairpin", {
  description: "Fix triangle routing to Cilium LB pool",
  type: "MASQUERADE",
  ipVersion: "IPV4",
  outInterface: lan.id,
  destinationFilter: { filterType: "ADDRESS_AND_PORT", address: "192.168.69.0/24" },
});

new unifi.Nat("lb_hairpin_v6", {
  description: "Fix triangle routing to Cilium LB pool (IPv6)",
  type: "MASQUERADE",
  ipVersion: "IPV6",
  ruleIndex: 1,
  outInterface: lan.id,
  sourceFilter: { filterType: "ADDRESS_AND_PORT", address: "2a01:e0a:e4b:aa31::/64" },
  destinationFilter: { filterType: "ADDRESS_AND_PORT", address: "2a01:e0a:e4b:aa32::/64" },
});

// Talos nodes resolve via Cloudflare directly so kubelet does not depend on the gateway.
const talosV4 = new unifi.FirewallGroup("talos_nodes_v4", {
  name: "Talos nodes",
  type: "address-group",
  members: ["192.168.1.41", "192.168.1.42"],
});

const talosV6Ips = ["2a01:e0a:e4b:aa31::42", "2a01:e0a:e4b:aa31::43"];

const talosV6 = new unifi.FirewallGroup("talos_nodes_v6", {
  name: "Talos nodes (IPv6)",
  type: "ipv6-address-group",
  members: talosV6Ips,
});

for (const [ipVersion, group, gatewayIp, index] of [
  ["IPV4", talosV4, "192.168.1.1", 4],
  ["IPV6", talosV6, "2a01:e0a:e4b:aa31::1", 6],
] as const) {
  const suffix = ipVersion === "IPV6" ? "_v6" : "";
  const destinationFilter = {
    filterType: "ADDRESS_AND_PORT",
    address: gatewayIp,
    invertAddress: true,
    port: "53",
  };

  new unifi.Nat(`lan_dns_exclude_talos${suffix}`, {
    description: `Keep Talos DNS off the gateway (${ipVersion})`,
    type: "DNAT",
    ipVersion,
    ruleIndex: index,
    exclude: true,
    protocol: "tcp_udp",
    inInterface: lan.id,
    sourceFilter: { filterType: "FIREWALL_GROUPS", firewallGroupIds: [group.id] },
    destinationFilter,
    ipAddress: gatewayIp,
    port: "53",
  });

  new unifi.Nat(`lan_dns_redirect${suffix}`, {
    description: `Redirect LAN DNS to gateway (${ipVersion})`,
    type: "DNAT",
    ipVersion,
    ruleIndex: index + 1,
    protocol: "tcp_udp",
    inInterface: lan.id,
    destinationFilter,
    ipAddress: gatewayIp,
    port: "53",
  });
}

// IPv6 DNAT to the gateway is not reliable on every firewall, so also drop
// whatever plain DNS still heads out.
new unifi.FirewallPolicy("block_lan_dns_v6", {
  name: "Block LAN DNS to the internet (IPv6)",
  action: "BLOCK",
  protocol: "tcp_udp",
  ipVersion: "IPV6",
  source: {
    zoneId: unifi.getFirewallZoneOutput({ name: "Internal" }).id,
    matchingTarget: "IP",
    ips: talosV6Ips,
    matchOppositeIps: true,
  },
  destination: {
    zoneId: unifi.getFirewallZoneOutput({ name: "External" }).id,
    matchingTarget: "ANY",
    portMatchingType: "SPECIFIC",
    port: "53",
  },
});
