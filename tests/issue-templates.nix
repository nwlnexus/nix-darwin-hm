# Shared issue templates (home/cli/claude/issue-templates.nix, nix-darwin-hm#215): linked into
# ~/projects/.github/ISSUE_TEMPLATE on the agent host, a personal Mac and the work-only Mac, replacing hand-kept
# copies (`force`); nothing when the option is off. Nothing is built.
{ flake, lib }:
let
  user = "nwilliams-lucas";
  linux = flake.homeConfigurations."${user}@ai-agent-host";
  mac = flake.darwinConfigurations.nwl-mstudio.config.home-manager.users.${user};
  work = flake.darwinConfigurations.dtlr-ai-agent-host.config.home-manager.users.${user};
  names = [
    "bug_report.yml"
    "config.yml"
    "feature_request.yml"
    "pipeline.yml"
    "task.yml"
  ];
  linked =
    c:
    map (n: n) (
      lib.filter (n: lib.hasPrefix "projects/.github/ISSUE_TEMPLATE/" n) (
        lib.attrNames (lib.filterAttrs (_: f: f.enable) c.home.file)
      )
    );
  expected = map (n: "projects/.github/ISSUE_TEMPLATE/${n}") names;
  off =
    (linux.extendModules {
      modules = [ { d.issueTemplates.enable = lib.mkOverride 40 false; } ];
    }).config;
in
{
  testIssueTemplatesAgentHost = {
    expr = linked linux.config;
    inherit expected;
  };
  testIssueTemplatesMac = {
    expr = linked mac;
    inherit expected;
  };
  testIssueTemplatesWorkOnly = {
    expr = linked work;
    inherit expected;
  };
  testIssueTemplatesForce = {
    expr = lib.all (n: linux.config.home.file.${n}.force) expected;
    expected = true;
  };
  testIssueTemplatesOff = {
    expr = linked off;
    expected = [ ];
  };
}
