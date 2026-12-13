# Ansible on workstations (#184): declared with a pinned Python, personal Macs only.
{ flake, lib }:
let
  user = "nwilliams-lucas";
  hmOf = host: flake.darwinConfigurations.${host}.config.home-manager.users.${user};
  mac = hmOf "nwl-mstudio";
  pkgNames = hm: map (p: p.name or "") hm.home.packages;
  has = hm: prefix: lib.any (n: lib.hasPrefix prefix n) (pkgNames hm);
in
{
  testAnsibleOnPersonalMac = {
    expr = [
      mac.d.cli.ansible.enable
      (has mac "python3-3.13")
      (has mac "ansible-lint")
    ];
    expected = [
      true
      true
      true
    ];
  };
  testAnsibleNotOnWorkOnlyHost = {
    expr = (hmOf "dtlr-ai-agent-host").d.cli.ansible.enable;
    expected = false;
  };
  testAnsibleNotOnServer = {
    expr = (hmOf "mmini-01").d.cli.ansible.enable;
    expected = false;
  };
  testAnsibleNotOnLinuxAgentHost = {
    expr = flake.homeConfigurations."${user}@ai-agent-host".config.d.cli.ansible.enable;
    expected = false;
  };
}
