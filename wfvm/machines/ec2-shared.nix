# The shared Windows machine on EC2 the Windows port is developed on (a pet, not cattle),
# configured in situ, from inside it. What was set up by hand moves here bit by bit, harmless
# parts first. On it:
#   nix-build wfvm/machines/ec2-shared.nix --arg repkgs <a repkgs checkout>
#   <out>\bin\wfvm-activate.cmd
{ repkgs }:
let
  wfvm = import ../. {
    inherit repkgs;
    system = "x86_64-windows";
  };
in
wfvm.inSitu {
  layers = [
    # what repkgs needs of Nix
    (wfvm.layers.nix-conf "experimental-features = nix-command ca-derivations dynamic-derivations recursive-nix")
    # claude, git's tools and the release Nix were put here by hand
    (wfvm.layers.user-path [ "%USERPROFILE%\\.local\\bin" ])
  ];
}
