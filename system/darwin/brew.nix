{
  config,
  lib,
  ...
}:
{
  homebrew = {
    enable = true;
    onActivation = {
      autoUpdate = true;
      upgrade = true;
      # Run `brew bundle --cleanup` on every rebuild: remove any tap, brew, or
      # cask NOT declared in this config. Keeps Homebrew fully declarative and
      # prevents stale taps (e.g. a renamed slp/krun) from lingering on disk and
      # colliding with their replacements ("Formulae found in multiple taps").
      # Trade-off: also removes anything installed manually with `brew install`
      # outside Nix.
      cleanup = "uninstall";
    };
    caskArgs = {
      fontdir = "~/Library/Fonts";
    };

    # Casks installed on all macOS hosts.
    casks =
      # A GUI app: only on hosts with a GUI profile, and never on work-only hosts (d.workOnly) or servers (d.server).
      lib.optionals
        (
          !config.d.workOnly.enable
          && !config.d.server.enable
          && (config.d.profiles.gui-small.enable || config.d.profiles.gui-full.enable)
        )
        [
          "obsidian"
          # Google's agent CLI; replaces the deprecated gemini-cli formula.
          "antigravity-cli"
        ]
      ++ [
        # Secrets scanner. Prefer the upstream tap cask over homebrew-core's
        # formula of the same name: both ship `betterleaks`, and having the cask
        # installed while the Brewfile asks for the formula makes `brew bundle`
        # load the cask (upgrade/cleanup) and then fail the formula link.
        # Used as a pre-commit gate — see home/cli/git/default.nix.
        "betterleaks/tap/betterleaks"
      ];

    # Third-party taps. Homebrew 6.0 gates untrusted taps; nix-darwin's `taps`
    # option can't emit `trusted: true`, so declare them as verbatim Brewfile
    # lines that both tap AND trust. Same pattern as modules/profiles/base.nix
    # / dev.nix. Critical under darwin-rebuild: activate runs
    # `sudo --user=… --set-home brew bundle` without XDG_CONFIG_HOME, so brew
    # reads ~/.homebrew/trust.json — interactive `brew trust` (which wrote
    # ~/.config/homebrew/trust.json) does not apply. See https://docs.brew.sh/Tap-Trust
    extraConfig = ''
      tap "betterleaks/tap", trusted: true
    '';
  };
}
