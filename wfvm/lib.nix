{ pkgs }:

{
  makeWindowsImage = attrs: import ./win.nix ({ inherit pkgs; } // attrs);
  layers = import ./layers { inherit pkgs; };
  utils = import ./utils.nix { inherit pkgs; };
  # configure the Windows machine this runs on, from inside it (insitu.nix)
  inSitu = attrs: import ./insitu.nix ({ inherit pkgs; } // attrs);
  # the same machine described declaratively, converged by one activation script (system.nix)
  system = config: import ./system.nix { inherit pkgs config; };
}
