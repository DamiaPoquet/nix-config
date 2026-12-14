# Declarative GPT + UEFI ESP + LUKS2 (cryptroot) + Btrfs subvolume layout for `workstation`.
# Used by `nixos-anywhere` with `--disk-encryption-keys /tmp/secret.key <local-keyfile>`.
{ lib, ... }:
{
  disko.devices = {
    disk.main = {
      type = "disk";
      # Before running nixos-anywhere, replace with the target drive's stable
      # /dev/disk/by-id/... path (or confirm /dev/nvme0n1 on the installer ISO).
      device = lib.mkDefault "/dev/nvme0n1";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "1G";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          luks = {
            size = "100%";
            content = {
              type = "luks";
              name = "cryptroot";
              # Temporary key file supplied during initial formatting via nixos-anywhere
              passwordFile = "/tmp/secret.key";
              extraFormatArgs = [
                "--type"
                "luks2"
                "--pbkdf"
                "argon2id"
              ];
              settings = {
                allowDiscards = true;
                bypassWorkqueues = true;
                # Auto-unlocks via AMD fTPM 2.0 once enrolled with systemd-cryptenroll (PCR 7);
                # falls back to passphrase / stage-1 initrd SSH (:2222) if TPM unlock is unavailable.
                crypttabExtraOpts = [ "tpm2-device=auto" ];
              };
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                subvolumes = {
                  "/@root" = {
                    mountpoint = "/";
                    mountOptions = [
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "/@home" = {
                    mountpoint = "/home";
                    mountOptions = [
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "/@nix" = {
                    mountpoint = "/nix";
                    mountOptions = [
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "/@log" = {
                    mountpoint = "/var/log";
                    mountOptions = [
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "/@libvirt" = {
                    mountpoint = "/var/lib/libvirt";
                    mountOptions = [ "noatime" ];
                  };
                };
              };
            };
          };
        };
      };
    };
  };
}
