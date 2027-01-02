{
  description = "Homelab tools";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;

      shell =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          # One line per platform: Renovate updates the version and hash together.
          fetch =
            repo: version: asset: sha256:
            pkgs.fetchurl {
              url = "https://github.com/${repo}/releases/download/${version}/${
                lib.replaceStrings [ "@version@" ] [ (lib.removePrefix "v" version) ] asset
              }";
              inherit sha256;
            };

          # Missing from nixpkgs, or older there than this repo needs.
          releases = {
            aarch64-darwin = {
              flate = fetch "home-operations/flate" "v0.8.3" "flate_@version@_darwin_arm64.tar.gz" "8c38f9f2bc67671a2ea20411dd930ed662334315a2469bff7d385a75f0f47c13";
              pulumi = fetch "pulumi/pulumi" "v3.284.0" "pulumi-v@version@-darwin-arm64.tar.gz" "5d2e9b8574d2cef9578496067db6ebc23b9b8010b38dc986c621a7da1ef2c2f3";
              talosctl = fetch "siderolabs/talos" "v1.15.0" "talosctl-darwin-arm64" "09128abdc02211ad46ff4061fddb35e677f899b01cb4d27eb88029a0a9fe88e6";
              yayamlls = fetch "home-operations/yamlls" "0.3.3" "yayamlls_@version@_darwin_arm64.tar.gz" "d1023656da187e2317840daf80da4d409fa80467c1fa5bec12c05e66b5398000";
            };
            x86_64-linux = {
              flate = fetch "home-operations/flate" "v0.8.3" "flate_@version@_linux_amd64.tar.gz" "b014584efef9ce2f6525f0c08ba5aaba6ee17310721b94ffe38d6c8bc44ef322";
              pulumi = fetch "pulumi/pulumi" "v3.284.0" "pulumi-v@version@-linux-x64.tar.gz" "99a2fbfe3ba54abc18f9be7683344a584ac0d16e1ae388ed4cc285847461e85b";
              talosctl = fetch "siderolabs/talos" "v1.15.0" "talosctl-linux-amd64" "609de34d0484df86edd70c75b6718e5de7260f11ca7b55cd68bc629d8fccd8da";
              yayamlls = fetch "home-operations/yamlls" "0.3.3" "yayamlls_@version@_linux_amd64.tar.gz" "d715388dedd1b374a9357006c74703bbf72e807845b52d10784d72c477435954";
            };
          };

          install =
            name: script:
            pkgs.runCommand name { src = releases.${system}.${name}; } ''
              mkdir -p $out/bin
              ${script}
            '';
        in
        pkgs.mkShellNoCC {
          JUST_UNSTABLE = "1";

          packages = [
            (install "flate" "tar -xzf $src -C $out/bin flate")
            (install "pulumi" "tar -xzf $src -C $out/bin --strip-components=1")
            (install "talosctl" "install -m755 $src $out/bin/talosctl")
            (install "yayamlls" "tar -xzf $src -C $out/bin yayamlls")
            (pkgs.python3.withPackages (ps: [
              ps.jmespath
              ps.ruamel-yaml
            ]))
            pkgs.gum
            pkgs.helmfile
            pkgs.jq
            pkgs.just
            pkgs.kubeconform
            pkgs.kubernetes-helm
            pkgs.kustomize
            pkgs.lefthook
            pkgs.minijinja
            pkgs.nodejs_26
            pkgs.oxfmt
            pkgs.prek
            pkgs.uv
            pkgs.vals
            pkgs.yq-go
          ];

          shellHook = ''
            export MINIJINJA_CONFIG_FILE="$(git rev-parse --show-toplevel)/.minijinja.toml"
          '';
        };
    in
    {
      devShells = lib.genAttrs [ "aarch64-darwin" "x86_64-linux" ] (system: {
        default = shell system;
      });
    };
}
