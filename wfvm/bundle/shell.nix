{ repkgs }:

(import repkgs { }).mkShell {
  packages = [ (import repkgs { }).go ];
  shellHook = ''
    unset GOPATH
  '';
}
