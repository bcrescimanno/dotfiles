{
  description = "Home Manager configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, home-manager, ... }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;

      pkgsFor = system: import nixpkgs {
        inherit system;
        config.allowUnfreePredicate = pkg: builtins.elem (nixpkgs.lib.getName pkg) [
          "claude-code"
        ];
      };

      # A helper that builds a home-manager configuration for a given
      # system architecture and list of modules. This avoids repeating
      # the same boilerplate for each machine.
      mkHome = system: modules:
        home-manager.lib.homeManagerConfiguration {
          pkgs = pkgsFor system;
          modules = modules;
        };


    in
    {
      # Only the machines this flake switches on its own: the Mac and the Arch
      # install. Every NixOS host gets its Home Manager from homelab-nix,
      # which imports homeModules below and layers its own modules on top, so
      # a standalone configuration of one of those would be both a trap (a
      # switch to it deletes what homelab-nix adds) and the wrong thing to
      # check (a different nixpkgs, and none of homelab-nix's modules).
      homeConfigurations = {
        "brian@liquidark" = mkHome "x86_64-linux" [
          ./machines/liquidark.nix
        ];

        "brian@mac" = mkHome "aarch64-darwin" [
          ./machines/mac.nix
        ];
      };

      # The per-host profiles homelab-nix imports, as
      # `inputs.dotfiles.homeModules.<name>`. This attribute set is the
      # interface between the repos: renaming or removing an entry breaks
      # homelab-nix, which .github/scripts/check-homelab.sh catches on the PR.
      homeModules = {
        celes = ./machines/celes.nix;
        liquidark-nixos = ./machines/liquidark-nixos.nix;
        terra = ./machines/terra.nix;
        aurynna = ./machines/aurynna.nix;
        orthanc = ./machines/orthanc.nix;
        pirateship = ./machines/pirateship.nix;
        rivendell = ./machines/rivendell.nix;
        mirkwood = ./machines/mirkwood.nix;
      };

      # Expose the standalone configurations as checks so `nix flake check`
      # evaluates them and catches Nix errors (undefined variables, type
      # errors, etc.) even with --no-build. homeModules are checked through
      # homelab-nix instead (check-homelab.sh), as they are actually used.
      checks = {
        x86_64-linux."brian@liquidark" =
          self.homeConfigurations."brian@liquidark".activationPackage;
        aarch64-darwin."brian@mac" =
          self.homeConfigurations."brian@mac".activationPackage;
      };

      devShells = forAllSystems (system:
          let pkgs = pkgsFor system;
          in {
            ruby = import ./devshells/ruby.nix { inherit pkgs; };
            cpp = import ./devshells/cpp.nix { inherit pkgs; };
            rust = import ./devshells/rust.nix { inherit pkgs; };
            default = import ./devshells/default.nix { inherit pkgs; };
          }
        );
    };
}
