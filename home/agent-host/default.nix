# Agent hosts (Linux standalone home-manager and nix-darwin): one Claude Code /
# Codex config dir per account, with the account picked by the project tree
# you're in (zsh prompt hook) or explicitly via claude-<acct> / codex-<acct>.
# Remote Control services (systemd user units on Linux, boot-time launchd daemons on
# macOS): ./services.nix. Off unless d.agentHost.enable; the Macs import this
# through system/darwin/agent-host.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.d.agentHost;
  home = config.home.homeDirectory;
  claudeDir = acct: "${home}/.claude-${acct}";
  codexDir = acct: "${home}/.codex-${acct}";
  accts = lib.attrNames cfg.accounts;

  # Accounts with a long-lived `claude setup-token` token, and where op-secrets writes it: inside the account's
  # 0700 config dir, never in the tree's .env (that file feeds the Remote Control service and every direnv shell,
  # and the token would override their /login credentials).
  tokenAccts = lib.filter (a: cfg.accounts.${a}.claudeOauthToken != null) accts;
  tokenFile = acct: "${claudeDir acct}/oauth-token";

  # claude-token: run the native claude with CLAUDE_CODE_OAUTH_TOKEN from the current account's token file, for
  # scripted/headless use (`claude-token -p ...`). The account follows CLAUDE_CONFIG_DIR (the zsh prompt hook sets
  # it from $PWD). Plain `claude` stays on /login so Remote Control and claude.ai connectors keep working.
  claudeToken = pkgs.writeShellScriptBin "claude-token" ''
    dir="''${CLAUDE_CONFIG_DIR:-${claudeDir cfg.defaultAccount}}"
    case "$dir" in
    ${
      lib.concatMapStrings (acct: ''
        ${lib.escapeShellArg (claudeDir acct)}) f=${lib.escapeShellArg (tokenFile acct)} ;;
      '') tokenAccts
    }  *)
        echo "claude-token: no long-lived token is configured for $dir" >&2
        exit 1
        ;;
    esac
    if [ ! -r "$f" ]; then
      echo "claude-token: $f is missing (has op-secrets run since the token was added?)" >&2
      exit 1
    fi
    export CLAUDE_CONFIG_DIR="$dir"
    # A token has no whitespace; strip all of it (a copy from the wrapped `claude setup-token` output adds spaces).
    CLAUDE_CODE_OAUTH_TOKEN="$(tr -d '[:space:]' < "$f")"
    export CLAUDE_CODE_OAUTH_TOKEN
    exec ${lib.escapeShellArg "${home}/.local/bin/claude"} "$@"
  '';
in
{
  imports = [
    ./services.nix
    ./second-brain.nix
    ./memory-compile.nix
    ./memory-wiki-sync.nix
    ./agent-jobs.nix
    ./kubeconfig.nix
    ./host-root.nix
  ];

  options.d.agentHost = {
    enable = lib.mkEnableOption "per-account Claude Code / Codex and Remote Control services";

    defaultAccount = lib.mkOption {
      type = lib.types.str;
      default = "personal";
      description = "Account used outside every account's project tree.";
    };

    accounts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            root = lib.mkOption {
              type = lib.types.str;
              description = "Project tree this account works in (Remote Control working directory).";
            };
            claudeOauthToken = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    source = lib.mkOption {
                      type = lib.types.str;
                      example = "op://Dev/<item-id>/credential";
                      description = "1Password reference of the token from `claude setup-token`.";
                    };
                    opAccount = lib.mkOption {
                      type = lib.types.str;
                      default = "my.1password.com";
                      description = "1Password account op-secrets reads the token from.";
                    };
                  };
                }
              );
              default = null;
              description = ''
                Long-lived `claude setup-token` token for this account's headless runs (the scheduled agent jobs,
                the memory compile and `claude-token`). Remote Control and claude.ai connectors cannot use such a
                token, so the Remote Control service and interactive sessions keep the /login credentials.
              '';
            };
            remoteControl = {
              claude = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Run the always-on Claude Code Remote Control service (claude-rc-<acct>) for this account.";
              };
              codex = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Run the always-on Codex Remote Control service (codex-rc-<acct>) for this account.";
              };
            };
          };
        }
      );
      default = { };
    };

    sudoGuard = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "Root work on this host goes through the fleet tool.";
      description = ''
        Turns on the agent-harness plugin's sudo-guard hook: visible root commands in agent sessions are refused.
        The text is added to the refusal and names this host's own way to do root work. `null` leaves it off.
        A signpost only: the hook cannot see root commands inside a script.
      '';
    };

    gitnexus.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Write the gitnexus MCP entry and mirror the gitnexus-* skills into every account dir.";
    };

    claudeOauthTokenFiles = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      internal = true;
      description = "Account -> file holding its long-lived Claude token, for accounts that set claudeOauthToken.";
    };

    agentPath = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      description = "PATH the agent services get (set by services.nix); the scheduled jobs in agent-jobs.nix reuse it.";
    };

    darwinDaemons = lib.mkOption {
      type = lib.types.attrsOf lib.types.attrs;
      # Set by services.nix when d.agentHost is enabled; empty otherwise.
      readOnly = true;
      internal = true;
      description = "macOS only: launchd serviceConfig per Remote Control unit, installed as LaunchDaemons by system/darwin/agent-host.nix.";
    };

    logDir = lib.mkOption {
      type = lib.types.str;
      default = "${home}/Library/Logs/agent-host";
      readOnly = true;
      description = "macOS only: where the launchd jobs (Remote Control daemons, second-brain pull agent) write <unit>.log.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.accounts ? ${cfg.defaultAccount};
        message = "d.agentHost.defaultAccount must name an entry in d.agentHost.accounts";
      }
    ];

    d.agentHost.claudeOauthTokenFiles = lib.genAttrs tokenAccts tokenFile;

    d.apps.onepassword.extraSecrets = lib.listToAttrs (
      map (
        acct:
        lib.nameValuePair "claude-oauth-token-${acct}" {
          type = "field";
          account = cfg.accounts.${acct}.claudeOauthToken.opAccount;
          inherit (cfg.accounts.${acct}.claudeOauthToken) source;
          dest = tokenFile acct;
          mode = "0600";
        }
      ) tokenAccts
    );

    home.packages = lib.optional (tokenAccts != [ ]) claudeToken;

    home.sessionVariables = {
      CLAUDE_CONFIG_DIR = claudeDir cfg.defaultAccount;
      CODEX_HOME = codexDir cfg.defaultAccount;
    };

    # Its existence turns the hook on (agent-harness hooks/sudo-guard.sh).
    xdg.configFile."agent-harness/sudo-guard" = lib.mkIf (cfg.sudoGuard != null) {
      text = cfg.sudoGuard + "\n";
    };

    # Per account: /brain command, only where the second-brain checkout exists (off on a work-only host). Skills,
    # agents and hooks come from the agent-harness plugin (home/cli/claude/harness.nix).
    home.file = lib.mkMerge (
      map (
        acct:
        lib.optionalAttrs cfg.secondBrain.enable {
          ".claude-${acct}/commands/brain.md".source = ../cli/claude/commands/brain.md;
        }
      ) accts
    );

    # Pick the account from $PWD at every prompt. Runs after direnv's hook
    # (registered earlier in .zshrc), so a repo's own .envrc can't drop it --
    # direnv only loads the nearest .envrc, which is why this isn't one.
    programs.zsh.initContent = lib.mkOrder 2000 ''
      _agent_host_account() {
        case "$PWD/" in
      ${
        lib.concatMapStrings (acct: ''
          ${cfg.accounts.${acct}.root}/*) export CLAUDE_CONFIG_DIR=${claudeDir acct} CODEX_HOME=${codexDir acct} ;;
        '') accts
      }    *) export CLAUDE_CONFIG_DIR=${claudeDir cfg.defaultAccount} CODEX_HOME=${codexDir cfg.defaultAccount} ;;
        esac
      }
      precmd_functions+=(_agent_host_account)
    '';

    # Codex refuses to start when CODEX_HOME doesn't exist; create every
    # account's config dirs up front (private: they hold credentials).
    home.activation.agentHostDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] (
      lib.concatMapStrings (acct: ''
        run install -d -m 0700 ${claudeDir acct}
        run install -d -m 0700 ${codexDir acct}
      '') accts
    );

    # launchd does not create the parent of StandardOutPath; make it before
    # setupLaunchAgents (re)loads the agents.
    home.activation.agentHostLogDir = lib.mkIf pkgs.stdenv.isDarwin (
      lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
        run install -d -m 0755 ${lib.escapeShellArg cfg.logDir}
      ''
    );

    # Per-account gitnexus Claude integration (home/cli/claude does ~/.claude).
    #
    # home/cli/claude installs the gitnexus skills into ~/.claude/skills and the MCP entry into ~/.claude.json
    # only (it no longer runs `gitnexus setup`, which also added search hooks). Write the
    # user-scope mcpServers.gitnexus entry and mirror the gitnexus-* skills
    # into every account dir. The entry runs the installed mise shim, not
    # `npx -y gitnexus@x mcp`: npx re-resolves against the registry on every
    # start (slow, and a TLS/network hiccup blows the 30s MCP connect timeout),
    # while the shim starts in <1s offline and resolves its own node.
    # Idempotent, fail-soft.
    home.activation.agentHostGitnexus = lib.mkIf cfg.gitnexus.enable (
      lib.hm.dag.entryAfter [ "gitnexusSetup" ] (
        lib.concatMapStrings (acct: ''
          SHIM=${lib.escapeShellArg "${home}/.local/share/mise/shims/gitnexus"}
          ACCT_DIR=${lib.escapeShellArg (claudeDir acct)}
          # Written even before the shim exists: on a fresh host the mise global is installed after the
          # first switch, and gating on `-x "$SHIM"` left the account without the server until another
          # switch. The entry starts working as soon as the shim appears.
          DST_JSON="$ACCT_DIR/.claude.json"
          [ -f "$DST_JSON" ] || { echo '{}' > "$DST_JSON"; chmod 600 "$DST_JSON"; }
          TMP="$(mktemp)"
          if ${pkgs.jq}/bin/jq --arg c "$SHIM" '.mcpServers.gitnexus = {type: "stdio", command: $c, args: ["mcp"]}' "$DST_JSON" > "$TMP" 2>/dev/null; then
            if cmp -s "$TMP" "$DST_JSON"; then rm -f "$TMP"; else chmod 600 "$TMP"; mv "$TMP" "$DST_JSON"; fi
          else
            rm -f "$TMP"
          fi
          for SKILL in ${home}/.claude/skills/gitnexus-*; do
            [ -d "$SKILL" ] || continue
            # cp onto a store symlink would fail. Only mirror real (gitnexus-written) dirs.
            [ -L "$SKILL" ] && continue
            run install -d -m 0755 "$ACCT_DIR/skills"
            run cp -rT "$SKILL" "$ACCT_DIR/skills/$(basename "$SKILL")"
          done
        '') accts
      )
    );
  };
}
