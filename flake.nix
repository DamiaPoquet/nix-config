{
  description = "Damià's declarative macOS (nix-darwin) & NixOS systems";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-homebrew.url = "github:zhaofengli/nix-homebrew";

    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };

    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      nix-darwin,
      home-manager,
      nix-homebrew,
      ...
    }:
    let
      user = {
        username = "dpoquet";
        fullName = "Damià Poquet Femenia";
        email = "7280397+DamiaPoquet@users.noreply.github.com";
      };

      mkDarwinSystem =
        {
          hostname,
          system ? "aarch64-darwin",
          extraModules ? [ ],
        }:
        nix-darwin.lib.darwinSystem {
          specialArgs = {
            inherit
              inputs
              self
              user
              hostname
              system
              ;
          };
          modules = [
            ./modules/darwin
            ./systems/darwin/${hostname}
            nix-homebrew.darwinModules.nix-homebrew
            home-manager.darwinModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "hm-backup";
                extraSpecialArgs = {
                  inherit inputs user;
                };
                users.${user.username} = import ./modules/home;
              };
            }
          ] ++ extraModules;
        };

      forAllSystems = nixpkgs.lib.genAttrs [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
    in
    {
      darwinConfigurations = {
        macbook = mkDarwinSystem {
          hostname = "macbook";
        };
      };

      # Ready for future NixOS workstations/servers sharing ./modules/home
      nixosConfigurations = { };

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);

      checks.aarch64-darwin = {
        macbook = self.darwinConfigurations.macbook.system;
      };
    };
}
