# Lanzaboote UEFI Secure Boot, systemd stage-1 initrd, AMD fTPM 2.0 auto-unlock
# support, and stage-1 initrd SSH fallback unlock for headless LUKS2 hosts.
{
  config,
  hostname,
  lib,
  pkgs,
  user,
  ...
}:
let
  sshKeys = config.users.users.${user.username}.openssh.authorizedKeys.keys;
  hasSshKeys = sshKeys != [ ];
in
{
  warnings = lib.optional (!hasSshKeys) ''
    No SSH public keys configured for ${user.username}; stage-1 initrd SSH LUKS unlock is
    disabled until you add at least one key in systems/nixos/${hostname}/default.nix.
  '';

  boot.initrd = {
    # Systemd stage-1 initrd is unconditional on NixOS 26.11+, supporting TPM2
    # auto-unlock (systemd-cryptenroll), systemd-networkd, and Lanzaboote UKIs.
    systemd.network = lib.mkIf hasSshKeys {
      enable = true;
      networks."10-lan" = {
        matchConfig.Name = "en* eth*";
        networkConfig.DHCP = "yes";
      };
    };

    # Common AM4 desktop Ethernet NIC drivers so initrd DHCP works out of the box
    # before host-specific hardware.nix is regenerated.
    availableKernelModules = [
      "r8169"
      "igb"
      "igc"
      "e1000e"
    ];

    network = lib.mkIf hasSshKeys {
      enable = true;
      ssh = {
        enable = true;
        # Separate port from stage-2 SSH (:22) to avoid known_hosts key clashes.
        port = 2222;
        hostKeys = [ "/etc/secrets/initrd/ssh_host_ed25519_key" ];
        authorizedKeys = map (key: ''command="systemd-tty-ask-password-agent --watch" ${key}'') sshKeys;
      };
    };
  };

  # Lanzaboote replaces systemd-boot with signed Unified Kernel Images (UKIs).
  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.loader.efi.canTouchEfiVariables = true;

  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
    configurationLimit = 10;

    # Generates /var/lib/sbctl keys on first boot and sets allowUnsigned during initial
    # nixos-anywhere installation so single-pass provisioning succeeds.
    # Key enrollment is performed explicitly with `sudo sbctl enroll-keys --microsoft`
    # so Microsoft's 3rd-party UEFI CA is retained for the NVIDIA GTX 1070 Option ROM.
    autoGenerateKeys.enable = true;
  };

  # AMD fTPM 2.0 support for unattended LUKS2 unlock bound to Secure Boot PCR 7.
  security.tpm2 = {
    enable = true;
    pkcs11.enable = true;
    tctiEnvironment.enable = true;
  };

  environment.systemPackages = with pkgs; [
    sbctl
    tpm2-tools
  ];
}
