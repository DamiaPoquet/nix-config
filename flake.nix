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

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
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

    homebrew-orca = {
      url = "github:stablyai/homebrew-orca";
      flake = false;
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      nix-darwin,
      home-manager,
      disko,
      lanzaboote,
      sops-nix,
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
          ]
          ++ extraModules;
        };

      mkNixosSystem =
        {
          hostname,
          system ? "x86_64-linux",
          extraModules ? [ ],
        }:
        nixpkgs.lib.nixosSystem {
          inherit system;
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
            disko.nixosModules.disko
            lanzaboote.nixosModules.lanzaboote
            sops-nix.nixosModules.sops
            ./modules/nixos
            ./systems/nixos/${hostname}
            home-manager.nixosModules.home-manager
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
          ]
          ++ extraModules;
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

      nixosConfigurations = {
        edge = mkNixosSystem {
          hostname = "edge";
        };
        fw0 = mkNixosSystem {
          hostname = "fw0";
        };
        nas = mkNixosSystem {
          hostname = "nas";
        };
        workstation = mkNixosSystem {
          hostname = "workstation";
        };
      };

      packages.x86_64-linux = {
        two-box-vpp-test = import ./tests/two-box-vpp-test.nix {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        };
      };

      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      checks = {
        aarch64-darwin = {
          macbook = self.darwinConfigurations.macbook.system;
        };
        x86_64-linux = {
          edge = self.nixosConfigurations.edge.config.system.build.toplevel;
          fw0 = self.nixosConfigurations.fw0.config.system.build.toplevel;
          nas = self.nixosConfigurations.nas.config.system.build.toplevel;
          workstation = self.nixosConfigurations.workstation.config.system.build.toplevel;
        };
      };
    };
}
