{ pkgs }:

{
  makeWindowsImage = attrs: import ./win.nix ({ inherit pkgs; } // attrs);
  layers = import ./layers { inherit pkgs; };
  utils = import ./utils.nix { inherit pkgs; };
  # configure the Windows machine this runs on, from inside it (insitu.nix)
  inSitu = attrs: import ./insitu.nix ({ inherit pkgs; } // attrs);
}
