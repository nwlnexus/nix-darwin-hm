# The Linux OS layer of an agent host with d.atlasExecLog as given, for tests: independent of the private input.
flake: atlasExecLog:
(flake.inputs.system-manager.lib.makeSystemConfig {
  specialArgs = {
    inherit (flake) inputs;
    user = "nwilliams-lucas";
    hostname = "linux-test";
  };
  modules = [
    ../../system/linux
    {
      nixpkgs.hostPlatform = "x86_64-linux";
      d = { inherit atlasExecLog; };
    }
  ];
}).config
