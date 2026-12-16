{
  description = "WFVM: Windows Functional Virtual Machine";

  inputs = {
    # its packages, and what WFVM needs of them, are on this branch for now
    repkgs = {
      url = "github:obsidiansystems/repkgs/windows-slop-fixes";
      flake = false;
    };
  };

  outputs = { self, repkgs }:
    let
      # only x64 is supported
      system = "x86_64-linux";

    in rec {
      lib = import ./wfvm { inherit repkgs system; };

      packages.${system} = rec {
        demoImage = import ./wfvm/demo-image.nix {
          inherit repkgs system self;
        };

        default = lib.utils.wfvm-run {
          name = "demo";
          image = demoImage;
          script =
            ''
            echo "Windows booted. Press Enter to terminate VM."
            read
            '';
          display = true;
        };
      };
    };
}
