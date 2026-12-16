import * as routeros from "@pulumi/routeros";

// LAN and the "Home" WireGuard VPN on the UCG.
const adminSources = "192.168.1.0/24,192.168.3.0/24";
// mktxp and Home Assistant reach api-ssl from pods.
const apiSources = "192.168.1.0/24,10.42.0.0/16";

const disabled: Record<string, number> = { telnet: 23, ftp: 21, www: 80, api: 8728 };

const off = Object.entries(disabled).map(
  ([name, port]) =>
    new routeros.IpService(`service-${name}`, { numbers: name, port, disabled: true }),
);

const certificate = new routeros.SystemCertificate("tls", {
  name: "switch",
  commonName: "router.erwanleboucher.dev",
  subjectAltName: "DNS:router.erwanleboucher.dev,IP:192.168.1.2",
  daysValid: 3650,
  keySize: "2048",
  keyUsages: ["digital-signature", "key-encipherment", "key-cert-sign", "tls-server"],
  signs: [{}],
});

for (const [name, port, address] of [
  ["www-ssl", 443, adminSources],
  ["api-ssl", 8729, apiSources],
] as const) {
  new routeros.IpService(
    `service-${name}`,
    { numbers: name, port, address, disabled: false, certificate: certificate.name },
    { dependsOn: off },
  );
}

for (const [name, port] of [
  ["ssh", 22],
  ["winbox", 8291],
] as const) {
  new routeros.IpService(`service-${name}`, {
    numbers: name,
    port,
    address: adminSources,
    disabled: false,
  });
}

new routeros.IpSshServer("ssh-server", { strongCrypto: true });

// MAC-Winbox stays on as the lockout recovery path.
new routeros.ToolMacServer("mac-server", { allowedInterfaceList: "none" });

new routeros.ToolBandwidthServer("bandwidth-server", { enabled: false });
