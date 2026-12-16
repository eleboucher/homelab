import * as unifi from "@pulumi/unifi";
import { requireEnv } from "./env";
import { iot } from "./iot";

new unifi.Setting("site", {
  doh: {
    state: "custom",
    serverNames: [],
    customServers: [
      // The stamp embeds the secret DoH path.
      { serverName: "blocky", sdnsStamp: requireEnv("BLOCKY_DOH_STAMP") },
    ],
  },
  mdns: {
    enabledFor: "all",
    mode: "custom",
    predefinedServices: ["google_chromecast", "apple_airPlay", "homeKit"],
    customServices: [{ name: "ESPHome", address: "_esphomelib._tcp.local" }],
  },
  // IPS costs line rate on the 8 Gbps WAN, so only the low-traffic IoT VLAN is inspected.
  ips: {
    ipsMode: "ips",
    advancedFilteringPreference: "manual",
    enabledNetworks: [iot.id],
    // The controller's defaults; it silently ignores IPS when the list is empty.
    enabledCategories: [
      "emerging-activex",
      "emerging-attackresponse",
      "botcc",
      "ciarmy",
      "compromised",
      "emerging-dns",
      "emerging-dos",
      "dshield",
      "emerging-exploit",
      "emerging-ftp",
      "emerging-imap",
      "emerging-malware",
      "emerging-mobile",
      "emerging-netbios",
      "emerging-p2p",
      "emerging-pop3",
      "emerging-rpc",
      "emerging-scan",
      "emerging-shellcode",
      "emerging-smtp",
      "emerging-snmp",
      "emerging-sql",
      "emerging-telnet",
      "emerging-tftp",
      "tor",
      "emerging-useragent",
      "emerging-voip",
      "emerging-webclient",
      "emerging-webserver",
      "emerging-webapps",
      "emerging-worm",
      "emerging-misc",
      "dark-web-blocker-list",
      "malicious-hosts",
    ],
  },
  mgmt: { ssh: { enabled: false } },
  usg: { sendRedirects: false, synCookies: true },
});
