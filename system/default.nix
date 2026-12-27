{ ... }:

{
  imports = [
    ../modules
    ./hm.nix
    ./nix.nix
    ./shells.nix
  ];

  # Localization
  time.timeZone = "America/New_York";
}
