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

  # ~/projects/work/.env is not an op-secrets secret: its token is placed by hand (tokenFiles.work).
  workEnvToken = pkgs.writeShellApplication {
    name = "work-env-token";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.gnugrep
      pkgs.jq
    ];
    text = builtins.readFile ./work-env-token.sh;
  };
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

    # `work` is also the source of OP_SERVICE_ACCOUNT_TOKEN in ~/projects/work/.env (work-env-token.sh).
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
      # The work ssh key (~/.ssh/gitlab-work-gl) is not here: it lives in the
      # work account's Employee vault, which no service account can read.
      # `just fetch-work-ssh-key` places it with your own sign-in.
      # Off when no secret is left after the filters (a server, d.server): op-secrets would otherwise still try
      # to authenticate and fail the switch on a host with no 1Password token.
      op-secrets = {
        enable = opSecrets != { };
        secrets = opSecrets;
      };
    }
    # Before op-secrets: the script takes the env file out of op-secrets' manifest, so that its orphan cleanup
    # does not delete the file, and a failing op-secrets run does not hold the token back.
    (mkIf (cfg.tokenFiles.work != null) {
      home.activation.workEnvToken = lib.hm.dag.entryBetween [ "op-secrets" ] [ "writeBoundary" ] ''
        run ${workEnvToken}/bin/work-env-token \
          ${lib.escapeShellArg cfg.tokenFiles.work} \
          ${lib.escapeShellArg "${config.home.homeDirectory}/projects/work/.env"} \
          ${lib.escapeShellArg "${config.home.homeDirectory}/.local/state/op-secrets/manifest.json"} \
          || warnEcho "work-env-token failed; ~/projects/work/.env may hold an old token"
      '';
    })
  ]);
}
