# inSitu on the Windows machine this is built on: one harmless layer, writing into
# %USERPROFILE%\\wfvm-insitu only. On Windows:
#   nix-build wfvm/demo-insitu.nix --arg repkgs <a repkgs checkout>, then <out>\bin\wfvm-activate.cmd
{ repkgs }:
let
  wfvm = import ./. {
    inherit repkgs;
    system = "x86_64-windows";
  };
in
wfvm.inSitu {
  dir = "$USERPROFILE/wfvm-insitu";
  layers = [
    {
      name = "hello";
      script = ''
        echo "hello from a WFVM layer" > greeting.txt
        win-put greeting.txt .
        win-exec "type greeting.txt > greeting-via-cmd.txt"
      '';
    }
  ];
}
