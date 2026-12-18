# `rdp-pubkey.enable = true`: RDP logons with SSH keys (github:nix-windows/rdp-pubkey, repkgs'
# `rdp-pubkey`), for the users' own `users.<name>.keys`. The registry values and files it
# declares, merged into the machine's (the machine's own winning). Options:
#   authorizedKeys ? { <user> = [ <key> ... ]; }  (default: every user's `keys`)
#   nla ? true: Network Level Authentication required, by rdp-pubkey's SSPI path (false: the
#     token alone at the logon screen, for clients without `librdppk_sspi.so`, and anyone who
#     reaches the port gets a logon screen)
#   restrictedAdmin ? true: an administrator's session is logged on from the NLA logon itself
#     (`DisableRestrictedAdmin` = 0); false leaves the value alone
#   extraSecurityPackages ? [ ]: `Security Packages` is declared whole (on Windows Server 2025
#     it is empty by default): a machine with packages of its own lists them here
#   package ? repkgs' rdp-pubkey
#
# It takes effect after a reboot (LSASS loads security packages at boot), which activation does
# not do. LSA protection is turned off (`RunAsPPL`): with it LSASS loads only Microsoft-signed
# packages. The keys go to `C:\ProgramData\rdp-pubkey\authorized_keys\<user>`, which `rdppk-ap`
# takes only as SYSTEM's or the administrators' (activation's are).
{
  pkgs,
  cfg,
  users,
}:
let
  inherit (pkgs) lib;
  bin = "${cfg.package or pkgs.rdp-pubkey}\\bin";
  authorizedKeys = cfg.authorizedKeys or (builtins.mapAttrs (_: u: u.keys) users);
  provider = "{26a0083d-045e-4b56-88b5-cf7300ce35af}";
  filter = "{0726893a-6567-4ded-8201-0ad454309f0c}";
  auth = "HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Authentication";
  # the credential provider and its filter, both in rdppk-cp.dll
  clsid = id: name: {
    "HKLM:\\SOFTWARE\\Classes\\CLSID\\${id}"."(default)" = name;
    "HKLM:\\SOFTWARE\\Classes\\CLSID\\${id}\\InprocServer32" = {
      "(default)" = "${bin}\\rdppk-cp.dll";
      ThreadingModel = "Apartment";
    };
  };
in
lib.optionalAttrs (cfg.enable or false) {
  registry = {
    "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Lsa" = {
      RunAsPPL = 0;
      "Security Packages" = cfg.extraSecurityPackages or [ ] ++ [ "${bin}\\rdppk-ap.dll" ];
    }
    // lib.optionalAttrs (cfg.restrictedAdmin or true) { DisableRestrictedAdmin = 0; };
    "${auth}\\Credential Providers\\${provider}"."(default)" = "rdp-pubkey";
    "${auth}\\Credential Provider Filters\\${filter}"."(default)" = "rdp-pubkey filter";
    "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Terminal Server\\WinStations\\RDP-Tcp" = {
      UserAuthentication = if cfg.nla or true then 1 else 0;
      fPromptForPassword = 0;
    };
    "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Terminal Server".fDenyTSConnections = 0;
  }
  // clsid provider "rdp-pubkey"
  // clsid filter "rdp-pubkey filter";

  # users without keys get no file
  files = builtins.listToAttrs (
    map (user: {
      name = "C:\\ProgramData\\rdp-pubkey\\authorized_keys\\${user}";
      value = lib.concatMapStringsSep "" (k: k + "\n") authorizedKeys.${user};
    }) (builtins.filter (u: authorizedKeys.${u} != [ ]) (builtins.attrNames authorizedKeys))
  );
}
