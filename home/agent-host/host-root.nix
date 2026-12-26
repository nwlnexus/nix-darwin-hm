# The user's side of d.hostRoot (system/linux/host-root; olympus-sdk#1736): host-switch, root-run and root-unlock.
{
  config,
  hostname,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.d.agentHost.hostRoot;
  app =
    name: vars:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [
        pkgs.diffutils
        pkgs.gitMinimal
      ];
      text = lib.toShellVars vars + "\n" + builtins.readFile (./host-root + "/${name}.sh");
    };
in
{
  options.d.agentHost.hostRoot = {
    enable = lib.mkEnableOption "the commands host-switch, root-run and root-unlock (needs d.hostRoot in the host's os part)";
    repo = lib.mkOption {
      type = lib.types.str;
      default = "nwlnexus/nix-darwin-hm";
      description = "The same repository as d.hostRoot.repo.";
    };
  };

  config = lib.mkIf (config.d.agentHost.enable && cfg.enable) {
    home.packages = [
      (app "host-switch" {
        REPO = cfg.repo;
        HOST = hostname;
        REV_FILE = "/run/olympus-switch/rev";
      })
      (app "root-run" { })
      # Asks for the password: the owner's to type.
      (pkgs.writeShellScriptBin "root-unlock" ''exec sudo /etc/olympus/root-unlock "$@"'')
    ];
  };
}
