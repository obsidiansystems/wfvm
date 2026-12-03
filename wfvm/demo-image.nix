{ repkgs
, system ? builtins.currentSystem
# Whether to generate just a script to start and debug the windows installation
, impureMode ? false
# Flake input `self`
, self ? null
}:

let
  pkgs = import ./repkgs.nix { inherit repkgs system; };
  wfvm =
    if self == null
    # nix-build
    then (import ./lib.nix { inherit pkgs; })
    # built from flake.nix
    else self.lib;
in
wfvm.makeWindowsImage {
  # Build install script & skip building iso
  inherit impureMode;

  # Custom base iso
  # windowsImage = pkgs.requireFile rec {
  #   name = "Win11_22H2_English_x64v1.iso";
  #   sha256 = "08mbppsm1naf73z8fjyqkf975nbls7xj9n4fq0yp802dv1rz3whd";
  #   message = "Get disk image ${name} from https://www.microsoft.com/en-us/software-download/windows11/";
  # };

  # impureShellCommands = [
  #   "powershell.exe echo Hello"
  # ];

  # User accounts
  # users = {
  #   artiq = {
  #     password = "1234";
  #     # description = "Default user";
  #     # displayName = "Display name";
  #     groups = [
  #       "Administrators"
  #     ];
  #   };
  # };

  # Auto login
  # defaultUser = "artiq";

  # fullName = "M-Labs";
  # organization = "m-labs";
  # administratorPassword = "12345";

  # Imperative installation commands, to be installed incrementally
  offlineInstallCommands =
    if impureMode
    then []
    else with wfvm.layers; [
      (collapseLayers [
        disable-autosleep
        disable-autolock
        disable-firewall
      ])
      anaconda3 msys2
    ];
  # These commands need internet. Adding commands here leads to one additional
  # layer at the end, that enables internet connection through the host
  # (restrict=off + no sandbox via script output).
  internetInstallCommands = [ wfvm.layers.internet-test ];

  # services = {
  #   # Enable remote management
  #   WinRm = {
  #     Status = "Running";
  #     PassThru = true;
  #   };
  # };

  # License key (required)
  # This is a generic volume license key (GVLK) from
  # https://learn.microsoft.com/en-us/windows-server/get-started/kms-client-activation-keys
  # Lets you install Windows, but does NOT activate it.
  # Fine for VMs, CI and testing.
  productKey = "MH37W-N47XK-V7XM9-C7227-GCQG9";
  imageSelection = "Windows 11 Pro N";


  # Locales
  # uiLanguage = "en-US";
  # inputLocale = "en-US";
  # userLocale = "en-US";
  # systemLocale = "en-US";

}
