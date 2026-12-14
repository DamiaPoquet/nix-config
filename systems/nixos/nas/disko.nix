# Declarative Disko layout for `nas`:
# - `disk.os`: Dedicated onboard-SATA OS drive (Hybrid BIOS EF02 + UEFI ESP + unencrypted Btrfs)
# - `disk.hdd1`..`hdd8`: 8x 3TB SATA HDDs on LSI HBA -> ZFS `tank` (4x 2-way mirrors / RAID10)
#   with OpenZFS native AES-256-GCM encryption unlocked post-boot over SSH (`nas-unlock`).
#
# During initial provisioning, pass the ZFS passphrase via:
#   nixos-anywhere --disk-encryption-keys /tmp/tank.key "$tank_key" ...
{ lib, user, ... }:
let
  mkZfsDisk = device: {
    type = "disk";
    device = lib.mkDefault device;
    content = {
      type = "gpt";
      partitions.zfs = {
        size = "100%";
        content = {
          type = "zfs";
          pool = "tank";
        };
      };
    };
  };

  mkNasDataset = mountpoint: {
    type = "zfs_fs";
    inherit mountpoint;
    mountOptions = [
      "noauto"
      "nofail"
    ];
    options = {
      canmount = "noauto";
      recordsize = "1M";
      snapdir = "visible";
    };
  };
in
{
  disko.devices = {
    disk = {
      # Onboard Intel C204 SATA Port 0: Intel DC 400GB Enterprise SSD (Media_Wearout=100, 0 bad sectors)
      os = {
        type = "disk";
        device = lib.mkDefault "/dev/disk/by-id/ata-INTEL_SSDSC1NA400G3_BTTV320303B1400BGN";
        content = {
          type = "gpt";
          partitions = {
            boot = {
              size = "1M";
              type = "EF02";
            };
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

      # Mirror 0 (age-balanced: older 68EUZN0 49.8k POH + newer 68N32N0 21.9k POH)
      hdd1 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68EUZN0_WD-WCC4N4ASKN9E";
      hdd2 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68N32N0_WD-WCC7K0TLY8PY";
      # Mirror 1 (age-balanced: older 68EUZN0 49.8k POH + newer 68N32N0 24.0k POH)
      hdd3 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68EUZN0_WD-WCC4N7TUYH2Y";
      hdd4 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68N32N0_WD-WCC7K7SXREJ2";
      # Mirror 2 (newer 68N32N0 30.2k POH + 32.6k POH, both 0 bad sectors)
      hdd5 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68N32N0_WD-WCC7K1VUYYPT";
      hdd6 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68N32N0_WD-WCC7K6NY8VS9";
      # Mirror 3: hdd7 (sdc, 47.6k POH) has 24 reallocated sectors; hdd8 (HBA phy-8:5) had no link!
      # Reseat/replace phy-8:5 (and optionally replace hdd7) or reduce to 3x2 mirrors before provisioning.
      hdd7 = mkZfsDisk "/dev/disk/by-id/ata-WDC_WD30EFRX-68EUZN0_WD-WCC4N4VC876F";
      hdd8 = mkZfsDisk "/dev/disk/by-id/ata-REPLACE_WITH_PHY5_3TB_HDD";
    };

    zpool.tank = {
      type = "zpool";
      mode.topology = {
        type = "topology";
        vdev = [
          {
            mode = "mirror";
            members = [
              "hdd1"
              "hdd2"
            ];
          }
          {
            mode = "mirror";
            members = [
              "hdd3"
              "hdd4"
            ];
          }
          {
            mode = "mirror";
            members = [
              "hdd5"
              "hdd6"
            ];
          }
          {
            mode = "mirror";
            members = [
              "hdd7"
              "hdd8"
            ];
          }
        ];
      };

      options = {
        ashift = "12";
        autotrim = "off";
      };

      rootFsOptions = {
        # lz4 adds near-zero CPU overhead on Ivy Bridge Xeon E3-1200 v2 while early-aborting
        # incompressible blocks before AES-256-GCM hardware encryption.
        compression = "lz4";
        acltype = "posixacl";
        xattr = "sa";
        dnodesize = "auto";
        atime = "off";
        normalization = "formD";
        utf8only = "on";
        canmount = "off";
        mountpoint = "none";

        encryption = "aes-256-gcm";
        keyformat = "passphrase";
        # Used only during initial `nixos-anywhere` formatting/mounting; switched to `prompt` below.
        keylocation = "file:///tmp/tank.key";
      };

      # Ensure the key is never read from disk after initial provisioning.
      postMountHook = ''
        zfs set keylocation=prompt tank
      '';

      datasets = {
        shares = mkNasDataset "/srv/shares";

        users = {
          type = "zfs_fs";
          options = {
            canmount = "off";
            mountpoint = "none";
          };
        };

        "users/${user.username}" = mkNasDataset "/srv/users/${user.username}";
        "users/mmartinez" = mkNasDataset "/srv/users/mmartinez";
      };
    };
  };
}
