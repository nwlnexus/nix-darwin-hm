# Ansible for workstations (nix-darwin-hm #184), declared instead of a hand-made pipx venv.
#
# The interpreter is pinned: ansible-core only supports the Python versions it was released for, and a
# `pipx reinstall` once picked a newer one and broke it. `ansible` (the community package) brings
# ansible-core plus the collections the olympus-infra roles use (community.general, ansible.posix);
# passlib is for the password_hash filter. ansible-lint comes from nixpkgs and carries its own interpreter.
#
# On by default on personal Macs only: not on work-only hosts, servers (Ansible runs them, they do not run
# it) or Linux agent hosts (those use `uvx --from ansible-core`, which this does not touch).
{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.d.cli.ansible;
  python = pkgs.python313;
  env = python.withPackages (ps: [
    ps.ansible
    ps.passlib
  ]);
in
{
  options.d.cli.ansible.enable = lib.mkOption {
    type = lib.types.bool;
    default = pkgs.stdenv.isDarwin && !config.d.workOnly.enable && !config.d.server.enable;
    defaultText = lib.literalExpression "pkgs.stdenv.isDarwin && !config.d.workOnly.enable && !config.d.server.enable";
    description = "Install ansible (pinned Python 3.13, with passlib) and ansible-lint.";
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      env
      pkgs.ansible-lint
    ];
  };
}
