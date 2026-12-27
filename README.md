# NWL's macOS and Linux Configuration

This repository contains my personal declarative configurations for macOS and Linux systems, managed using Nix Flakes. It aims to create a reproducible and consistent environment across multiple machines.

## Core Technologies

* [Nix](https://nixos.org/): A powerful package manager and build system.
* [Nix Flakes](https://nixos.wiki/wiki/Flakes): A new, improved way to manage Nix expressions and dependencies.
* [nix-darwin](https://github.com/LnL7/nix-darwin): To manage macOS configurations with Nix.
* [home-manager](https://github.com/nix-community/home-manager): To manage user-specific environments (dotfiles, packages) declaratively.

## Structure

The repository is organized as follows:

* `flake.nix`: The entry point for the Nix Flake, defining inputs and outputs.
* `hosts/`: Contains host-specific configurations for each machine.
* `system/`: Contains system-level configurations, separated for `darwin` and `linux` (system-manager).
* `tests/`: Nix evaluation tests (`just test`) and the darwin config-snapshot gate (`just check-darwin`).
* `home/`: Contains user-level configurations managed by `home-manager`.
* `modules/`: Contains reusable Nix modules used across different configurations.

## Usage

To apply the configuration for a specific host, you first need to identify the hostname. You can list all available host configurations by running:

```bash
nix flake show
```

This will show outputs like `darwinConfigurations.NWL-MBM2`.

### Applying on a Linux agent host (Ubuntu)

Headless Ubuntu hosts are managed by standalone home-manager plus [system-manager](https://github.com/numtide/system-manager). Bootstrap a new host with `scripts/bootstrap-agent-host.sh` (see the "Agent hosts" section of `AGENTS.md`), then apply changes with:

```bash
scripts/linux-switch.sh
```

### Applying on macOS

To apply the configuration on a macOS machine using `nix-darwin`, run:

```bash
darwin-rebuild switch --flake .#<hostname>
```

Or if you don't have `darwin-rebuild` in your path:

```bash
nix run nix-darwin -- switch --flake .#<hostname>
```
