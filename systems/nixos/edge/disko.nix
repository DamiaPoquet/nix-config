# Declarative Hybrid BIOS (EF02) + UEFI Removable (EF00) GPT + Btrfs layout for Ginernet `edge`
# (10 GB NVMe KVM disk, unencrypted for unattended Proxmox cloud reboots).
{ lib, ... }:
{
  disko.devices = {
    disk.main = {
      type = "disk";
      # Ginernet Proxmox KVM exposes VirtIO SCSI (/dev/sda) or VirtIO Block (/dev/vda);
      # confirm with `lsblk` before running `nixos-anywhere`.
      device = lib.mkDefault "/dev/sda";
      content = {
        type = "gpt";
        partitions = {
          boot = {
            size = "1M";
            type = "EF02";
          };
          ESP = {
            size = "512M";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          root = {
            size = "100%";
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
              };
            };
          };
        };
      };
    };
  };
}
