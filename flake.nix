{
  description = "Nebula lighthouses / jumphosts on OCI Always Free A1 VMs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      disko,
      sops-nix,
      deploy-rs,
      ...
    }:
    let
      system = "aarch64-linux";

      # One entry per VM. The Nebula identity (name, overlay IP) lives in secrets/<name>.yaml.
      hosts = {
        jumphost-1 = {
          publicIp = "129.213.176.29";
        };
        jumphost-2 = {
          publicIp = "129.80.18.138";
        };
        jumphost-3 = {
          publicIp = "157.151.252.34";
        };
      };

      mkHost =
        name: _:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            hostName = name;
          };
          modules = [
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            ./modules/oci.nix
            ./modules/jumphost.nix
          ];
        };
    in
    {
      nixosConfigurations = nixpkgs.lib.mapAttrs mkHost hosts;

      deploy.nodes = nixpkgs.lib.mapAttrs (name: host: {
        hostname = host.publicIp;
        sshUser = "root";
        profiles.system = {
          user = "root";
          path = deploy-rs.lib.${system}.activate.nixos self.nixosConfigurations.${name};
        };
      }) hosts;

      checks.${system} = deploy-rs.lib.${system}.deployChecks self.deploy;
    };
}
