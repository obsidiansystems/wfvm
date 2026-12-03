# WFVM, built from repkgs (https://github.com/repkgs-org/repkgs): a Windows image in a fresh VM
# (makeWindowsImage) or the Windows machine Nix runs on configured in situ (inSitu). The rest of
# WFVM takes the nixpkgs-shaped `pkgs` repkgs.nix makes from repkgs.
{
  repkgs,
  system ? builtins.currentSystem,
}:
import ./lib.nix { pkgs = import ./repkgs.nix { inherit repkgs system; }; }
