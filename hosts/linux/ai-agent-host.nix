# Headless Ubuntu host for AI agent sessions (Remote Control).
# Discovered by flake.nix: filename = hostname. Outputs:
#   homeConfigurations."nwilliams-lucas@ai-agent-host"  (home)
#   systemConfigs.ai-agent-host                       (os, system-manager)
{
  platform = "x86_64-linux";

  home =
    { config, ... }:
    {
      # Personal-only (olympus-sdk#693, home/personal-only.nix): no work account, tree, secret or git/ssh
      # config here. Work agents run on dtlr-ai-agent-host.
      d.personalOnly.enable = true;

      d.apps.onepassword = {
        gui = false;
        tokenFiles.personal = "${config.home.homeDirectory}/.config/personal/1penv";
      };

      # Only what nixpkgs lacks or lags badly on; Nix stays the default.
      # No atlas brew here: atlas runs on this host from its own self-updating install in /usr/local/bin, and a
      # Homebrew copy first in PATH shadows it with an old version.
      d.linuxbrew = {
        enable = true;
        brews = [
          "neonctl"
          "flyctl"
          "argocd"
        ];
      };

      # Declared ansible (home/cli/ansible.nix) for the owner's and agents' ansible runs here, instead of
      # `uvx --from ansible-core` per call; keep OP_* set, the plays read 1Password through it.
      d.cli.ansible.enable = true;

      d.agentHost = {
        enable = true;
        accounts = {
          personal = {
            root = "${config.home.homeDirectory}/projects/personal";
            # Long-lived `claude setup-token` token (Dev/ai-agent-host-claude-token, one year from 2026-12-13) for the
            # headless runs only: goal runner, readout, memory compile, `claude-token`. Remote Control and
            # interactive sessions stay on /login (the token can't do Remote Control or claude.ai connectors).
            claudeOauthToken.source = "op://Dev/s6hlega2p2kpssabblaxqz52s4/credential";
          };
        };
      };

      # Agent sessions here do not run root commands themselves (olympus-sdk#1736).
      d.agentHost.sudoGuard = ''
        Root work on this host goes through atlas: fleet_catalogue lists what you may run here, and fleet_run with
        command "propose" asks the owner to approve anything else. host-switch applies merged main of nix-darwin-hm.
        When atlas or Hermes is down, the owner can open root for 30 minutes (root-unlock); then use: root-run COMMAND.'';

      # host-switch, root-run and root-unlock; the root side is d.hostRoot below.
      d.agentHost.hostRoot.enable = true;

      # Scheduled agent jobs (home/agent-host/agent-jobs.nix): the weekly readout issue (olympus-sdk#573) and the
      # headless goal runner (#572), and the managed agents (#1691). Only this host runs them.
      d.agentHost.jobs = {
        readout.enable = true;
        goalRunner.enable = true;
        memoryReports.enable = true;
        managedAgents = {
          disk = "*-*-* 13:00:00 UTC";
          updates = "Fri *-*-* 14:00:00 UTC";
        };
      };

      # Read-only kubectl through the Tailscale operator's API-server proxy (olympus-sdk#935): context
      # compute-hub, group olympus:agents-view, no credential on the host. Written only once the admin
      # kubeconfig is gone (home/agent-host/kubeconfig.nix).
      d.agentHost.kubeconfig.enable = true;

      # Picks this host's entry of hostContainment in the autoMode source (home/cli/claude/harness.nix,
      # olympus-sdk#576 layer 2).
      d.claudeHarness.settings.autoModeHost = "ai-agent-host";
      # The claude.ai connectors of the account stay out of the sessions here; the Macs keep them (olympus-sdk#1743).
      # This value replaces the module's default, so isolatePeerMachines is repeated. To turn the connectors on
      # again, set false: the merge never removes a key.
      d.claudeHarness.settings.extra = {
        isolatePeerMachines = true;
        disableClaudeAiConnectors = true;
      };
      # Cloud sessions and cloud scheduled tasks bring the account's connectors, so sessions here do not start them
      # (olympus-sdk#1743). A message can also wake a cloud session that exists, so that tool is refused too. Listing
      # sessions, SendMessage between the sessions of this host, local timers and Remote Control stay.
      d.claudeHarness.settings.deny = [
        "RemoteTrigger"
        "mcp__claude-code-remote__create_session"
        "mcp__claude-code-remote__create_trigger"
        "mcp__claude-code-remote__update_trigger"
        "mcp__claude-code-remote__fire_trigger"
        "mcp__claude-code-remote__send_message"
        "mcp__claude-code-remote__unarchive_session"
        "Agent(isolation:remote)"
        "Bash(claude --cloud*)"
        "Bash(claude * --cloud*)"
        "Bash(claude --remote *)"
        "Bash(claude * --remote *)"
        "Bash(claude --environment*)"
        "Bash(claude * --environment*)"
        "Bash(claude ultrareview*)"
        "Bash(claude * ultrareview*)"
        "Bash(claude *code-review ultra*)"
      ];

      # Memory comes from the olympus-memory plugin (olympus-sdk#753): ~/.claude-personal declares the private
      # olympus-private marketplace and enables olympus-memory; its /olympus-memory:setup writes ~/.config/memory
      # (key field ai-agent-host-personal of Dev/memory-gateway-keys). ~/.claude stays unwired (owner decision H17).
      d.claudeHarness.plugins.private.enable = true;
      # The atlas MCP server (olympus-os W11): read-only host tools for Claude Code; enabled last, after the canary and nwl-mstudio.
      d.claudeHarness.atlasMcp.enable = true;
    };

  os =
    { inputs, lib, ... }:
    let
      # The private telemetry source, as in home/cli/claude/harness.nix: the collector's address stays out of this
      # repository. CI builds against a stub without the file.
      telemetry = "${inputs.olympus-sdk}/config/claude/telemetry.json";
    in
    {
      nixpkgs.hostPlatform = "x86_64-linux";

      # The switch job for merged main and the 30-minute root unlock (olympus-sdk#1736).
      d.hostRoot.enable = true;

      # Ship the atlas exec record to the collector that takes this host's Claude telemetry (olympus-sdk#1656).
      d.atlasExecLog = lib.mkIf (builtins.pathExists telemetry) {
        enable = true;
        endpoint = (lib.importJSON telemetry).endpoint;
      };
    };
}
