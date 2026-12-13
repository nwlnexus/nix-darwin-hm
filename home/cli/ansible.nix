# Ansible for workstations (nix-darwin-hm #184), declared instead of a hand-made pipx venv.
#
# The interpreter is pinned: ansible-core only supports the Python versions it was released for, and a
# `pipx reinstall` once picked a newer one and broke it. `ansible` (the community package) brings
# ansible-core plus the collections the olympus-infra roles use (community.general, ansible.posix);
# passlib is for the password_hash filter. ansible-lint comes from nixpkgs and carries its own interpreter.
#
# On by default on personal Macs: not on work-only hosts or servers (Ansible runs them, they do not run it).
# Linux agent hosts opt in per host (ai-agent-host does); `uvx --from ansible-core` keeps working there.
{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.d.cli.ansible;
  python = pkgs.python313;
  # ansible-core must be listed itself: withPackages links only the listed packages' bin/, and the
  # `ansible` collections bundle has none (it only pulls ansible-core in as a dependency).
  env = python.withPackages (ps: [
    ps.ansible-core
    ps.ansible
    ps.passlib
  ]);
in
{
  options.d.cli.ansible.enable = lib.mkOption {
    type = lib.types.bool;
    default = pkgs.stdenv.isDarwin && !config.d.workOnly.enable && !config.d.server.enable;
    defaultText = lib.literalExpression "pkgs.stdenv.isDarwin && !config.d.workOnly.enable && !config.d.server.enable";
    description = "Install ansible (pinned Python 3.13, with the community collections and passlib) and ansible-lint.";
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      env
      pkgs.ansible-lint
    ];
  };
}
