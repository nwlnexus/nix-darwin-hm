# home/cli/claude/issue-templates.nix
# The shared GitHub issue templates (nix-darwin-hm#215). The global Claude rule "Issue Templates" has sessions copy
# ~/projects/.github/ISSUE_TEMPLATE/*.yml into a repo under ~/projects/{work,personal} that has none, adapting
# pipeline.yml's workflow names. This links a versioned, neutral set there on every host, work and personal alike,
# so the source is the same everywhere and a switch replaces any hand-kept copy (`force`). Edit the files in
# ./issue-templates, not in ~/projects/.github.
{ config, lib, ... }:
let
  cfg = config.d.issueTemplates;
  names = [
    "bug_report.yml"
    "config.yml"
    "feature_request.yml"
    "pipeline.yml"
    "task.yml"
  ];
in
{
  options.d.issueTemplates.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Link the shared issue templates into ~/projects/.github/ISSUE_TEMPLATE.";
  };

  config.home.file = lib.mkIf cfg.enable (
    lib.listToAttrs (
      map (name: {
        name = "projects/.github/ISSUE_TEMPLATE/${name}";
        value = {
          source = ./issue-templates + "/${name}";
          force = true;
        };
      }) names
    )
  );
}
