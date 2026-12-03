{ repkgs, system ? builtins.currentSystem }:

let
  pkgs = import ./repkgs.nix { inherit repkgs system; };
  wfvm = import ./lib.nix { inherit pkgs; };
in
  wfvm.utils.wfvm-run {
    name = "demo-ssh";
    image = import ./demo-image.nix { inherit repkgs system; };
    isolateNetwork = false;
    script = ''
      ${pkgs.sshpass}/bin/sshpass -p1234 -- ${pkgs.openssh}/bin/ssh -p 2022 wfvm@localhost -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
    '';
  }
