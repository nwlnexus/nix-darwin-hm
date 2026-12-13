{
  config,
  pkgs,
  lib,
  ...
}:

with lib;

let
  cfg = config.d.apps.onepassword;

  tokenCommand =
    account:
    let
      file = if account == "dtlrinc.1password.com" then cfg.tokenFiles.work else cfg.tokenFiles.personal;
    in
    if file == null then null else "cat ${lib.escapeShellArg file}";

  withToken = s: s // { serviceAccountTokenCommand = tokenCommand (s.account or null); };
  opSecrets = mapAttrs (_: withToken) (
    filterAttrs (_: s: cfg.allowedAccounts == null || elem (s.account or null) cfg.allowedAccounts) (
      removeAttrs (
        {
          gitlab-work = {
            type = "sshKey";
            account = "my.1password.com";
            source = "op://Dev/44adgxe36ozbj2jyhwg3dfdyui";
            dest = "${config.home.homeDirectory}/.ssh/gitlab-work-gl";
            writePublicKey = true;
          };
          github-personal = {
            type = "sshKey";
            account = "my.1password.com";
            source = "op://Dev/ta7qkekssx6z5v2f27bksaotzi";
            dest = "${config.home.homeDirectory}/.ssh/id_ed25519";
            writePublicKey = true;
            # No per-secret overrides — inherits module-level account + token.
          };
          personal-env = {
            account = "my.1password.com";
            template = ../secrets/personal-env.tpl;
            dest = "${config.home.homeDirectory}/projects/personal/.env";
            mode = "0600";
          };
          work-env = {
            account = "dtlrinc.1password.com";
            template = ../secrets/work-env.tpl;
            dest = "${config.home.homeDirectory}/projects/work/.env";
            mode = "0600";
          };
          op-connect-env = {
            account = "my.1password.com";
            template = ../secrets/op-connect.tpl;
            dest = "${config.home.homeDirectory}/projects/personal/.op-connect";
            mode = "0600";
          };
        }
        // cfg.extraSecrets
      ) cfg.excludeSecrets
    )
  );
in

{
  options.d.apps.onepassword = {
    enable = mkOption {
      type = types.bool;
      default = true;
    };

    ssh = mkOption {
      type = types.submodule {
        options = {
          # https://developer.1password.com/docs/ssh/get-started
          key = mkOption {
            type = types.str;
            default = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBvhX5961G5kV7a9/p6nEBriBRUqE691VCcRDkot8EXD";
          };

          agent = mkOption {
            type = types.str;
            default =
              if pkgs.stdenv.isDarwin then
                "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
              else
                "~/.1password/agent.sock";
          };

          sign = mkOption {
            type = types.str;
            default =
              if pkgs.stdenv.isDarwin then
                "/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
              else
                "${pkgs._1password-gui}/share/1password/op-ssh-sign";
          };
        };
      };
      default = { };
    };

    # Desktop-app integration: SSH agent socket, op-ssh-sign commit signing,
    # and GUI autostart. Off on headless hosts.
    gui = mkOption {
      type = types.bool;
      default = true;
    };

    # Raw service-account token files for unattended op-secrets runs. When
    # set, each secret gets a per-secret serviceAccountTokenCommand for its
    # account (op-secrets drops the module-level token for any secret that
    # sets `account`, which all of ours do).
    # Secrets to leave out on this host, by name (e.g. ones whose vault a
    # service account can't read).
    # Secrets other modules add (same shape as op-secrets.secrets entries). They pass through the same
    # allowedAccounts/excludeSecrets filters and get the same service-account token command as the ones above;
    # home/agent-host/default.nix adds each account's Claude long-lived token here.
    extraSecrets = mkOption {
      type = types.attrsOf types.attrs;
      default = { };
    };

    excludeSecrets = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };

    # Accounts op-secrets may read from on this host; null = every account. A work-only host
    # (home/work-only.nix) narrows it to the work account, so a personal secret added later is left out too.
    allowedAccounts = mkOption {
      type = types.nullOr (types.listOf types.str);
      default = null;
    };

    tokenFiles = {
      personal = mkOption {
        type = types.nullOr types.str;
        default = null;
      };
      work = mkOption {
        type = types.nullOr types.str;
        default = null;
      };
    };
  };

  config = mkIf cfg.enable (mkMerge [
    (mkIf cfg.gui {
      # Use for SSH Authentication and Signing
      d.shell.variables = {
        SSH_AUTH_SOCK = cfg.ssh.agent;
      };

      programs.ssh.extraConfig = ''
        IdentityAgent "${cfg.ssh.agent}"
      '';

      # Load 1Password Shell Plugins
      d.shell.sources = [
        "$HOME/.config/op/plugins.sh"
      ];

      d.autostart._1password-gui = {
        exec = "1password --silent";
      };
    })
    {

      # SSH keys are materialized to disk via the nix-op-secrets module
      # (imported in system/hm.nix). A secret gets a service-account token only
      # when the host sets `d.apps.onepassword.tokenFiles.{personal,work}`
      # (see `tokenCommand` above); otherwise op-secrets falls back to the
      # desktop app's CLI integration, which fails under `darwin-rebuild` when
      # the app is locked or the integration is off. Write the token file
      # out-of-band before running nix:
      #
      #     mkdir -p ~/.config/personal && chmod 700 ~/.config/personal
      #     ( umask 077 \
      #         && grep -E '^OP_SERVICE_ACCOUNT_TOKEN=' ~/projects/personal/.env \
      #              | head -n1 | cut -d= -f2- | tr -d '"' | tr -d "'" \
      #              > ~/.config/personal/1penv \
      #     )
      #     chmod 600 ~/.config/personal/1penv
      #
      # Filename uses `1penv` rather than `env` to avoid collision with the
      # many tools that auto-source `~/.config/*/env` files. If the file is
      # absent, op-secrets falls back to interactive auth.
      #
      # Autonomous-run expectation: every secret in this block is expected to
      # come from the module-level account (`my.1password.com`). The work key
      # below is the explicit exception — its per-secret `account` override
      # causes op-secrets to drop the module token for that fetch and fall
      # back to the interactive `op` session for `dtlrinc.1password.com`
      # (provided by the 1Password desktop app's CLI integration). If you need
      # work to be autonomous as well, give it its own
      # `serviceAccountTokenCommand` pointing at a work-account token file.
      # Off when no secret is left after the filters (a server, d.server): op-secrets would otherwise still try
      # to authenticate and fail the switch on a host with no 1Password token.
      op-secrets = {
        enable = opSecrets != { };
        secrets = opSecrets;
      };
    }
  ]);
}
