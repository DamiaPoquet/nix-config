# OpenZFS encrypted storage management, post-boot SSH unlock helpers, Sanoid
# snapshots, monthly scrubs, and SMART monitoring for headless NAS hosts.
{
  lib,
  pkgs,
  user,
  ...
}:
let
  mountUnits = [
    "srv-shares.mount"
    "srv-users-${user.username}.mount"
    "srv-users-mmartinez.mount"
  ];
  mountUnitsArg = lib.escapeShellArgs mountUnits;

  nasUnlock = pkgs.writeShellApplication {
    name = "nas-unlock";
    runtimeInputs = with pkgs; [
      coreutils
      systemd
      util-linux
      zfs
    ];
    text = ''
      if [[ $EUID -ne 0 ]]; then
        exec /run/wrappers/bin/sudo "$0" "$@"
      fi

      if ! zpool list -H tank >/dev/null 2>&1; then
        echo "Importing ZFS pool 'tank'..."
        zpool import -d /dev/disk/by-partlabel tank
      fi

      keystatus="$(zfs get -H -o value keystatus tank)"
      if [[ "$keystatus" != "available" ]]; then
        echo "Unlocking encrypted ZFS pool 'tank' (AES-256-GCM)..."
        zfs load-key tank
      else
        echo "ZFS pool 'tank' key is already loaded."
      fi

      echo "Mounting ZFS datasets..."
      systemctl start ${mountUnitsArg}

      if [[ "$(stat -c '%G:%a' /srv/shares)" != "smbusers:2770" ]]; then
        chown root:smbusers /srv/shares
        chmod 2770 /srv/shares
      fi

      if [[ "$(stat -c '%U:%a' "/srv/users/${user.username}")" != "${user.username}:700" ]]; then
        chown "${user.username}:users" "/srv/users/${user.username}"
        chmod 0700 "/srv/users/${user.username}"
      fi

      if [[ "$(stat -c '%U:%a' /srv/users/mmartinez)" != "mmartinez:700" ]]; then
        chown mmartinez:mmartinez /srv/users/mmartinez
        chmod 0700 /srv/users/mmartinez
      fi

      echo "Starting Samba SMB3 server..."
      systemctl start samba-smbd.service

      echo ""
      zpool status -x tank
      if [[ -r /sys/module/icp/parameters/icp_aes_impl ]]; then
        echo "ZFS AES engine: $(cat /sys/module/icp/parameters/icp_aes_impl)"
        echo "ZFS GCM engine: $(cat /sys/module/icp/parameters/icp_gcm_impl)"
      fi
      df -h /srv/shares "/srv/users/${user.username}" /srv/users/mmartinez
    '';
  };

  nasLock = pkgs.writeShellApplication {
    name = "nas-lock";
    runtimeInputs = with pkgs; [
      coreutils
      systemd
      zfs
    ];
    text = ''
      if [[ $EUID -ne 0 ]]; then
        exec /run/wrappers/bin/sudo "$0" "$@"
      fi

      echo "Stopping Samba SMB3 server..."
      systemctl stop samba-smbd.service

      echo "Unmounting ZFS datasets..."
      systemctl stop ${mountUnitsArg}

      if zpool list -H tank >/dev/null 2>&1; then
        if [[ "$(zfs get -H -o value keystatus tank)" == "available" ]]; then
          echo "Unloading ZFS encryption key for 'tank'..."
          zfs unload-key tank
        fi
        echo "Pool 'tank' keystatus: $(zfs get -H -o value keystatus tank)"
      else
        echo "Pool 'tank' is not imported."
      fi
    '';
  };
in
{
  boot = {
    supportedFilesystems = [ "zfs" ];
    zfs = {
      extraPools = [ "tank" ];
      devNodes = "/dev/disk/by-partlabel";
      forceImportRoot = false;
      forceImportAll = false;
      # Boot NixOS 100% unattended; unlock `tank` on demand over SSH via `nas-unlock`.
      requestEncryptionCredentials = false;
    };
  };

  # Read-only stub mountpoints prevent accidental writes to the OS SSD while `tank` is locked.
  systemd.tmpfiles.rules = [
    "d /srv/shares 0555 root root -"
    "d /srv/users 0555 root root -"
    "d /srv/users/${user.username} 0555 root root -"
    "d /srv/users/mmartinez 0555 root root -"
  ];

  # Monthly bitrot verification across all 4 mirror vdevs (works even while `tank` is locked).
  services.zfs.autoScrub = {
    enable = true;
    interval = "monthly";
    pools = [ "tank" ];
  };

  # Automated ZFS snapshots & pruning across shared and private user datasets
  # (works on ciphertext even when `tank` is locked).
  services.sanoid = {
    enable = true;
    templates.nas = {
      hourly = 24;
      daily = 30;
      monthly = 6;
      yearly = 0;
      autosnap = true;
      autoprune = true;
    };
    datasets = {
      "tank/shares".useTemplate = [ "nas" ];
      "tank/users/${user.username}".useTemplate = [ "nas" ];
      "tank/users/mmartinez".useTemplate = [ "nas" ];
    };
  };

  # Direct SMART health monitoring across onboard SATA + LSI IT-mode HBA drives:
  # daily short self-test at 02:00, weekly extended self-test Saturday at 03:00,
  # skip waking drives in standby, and log >=4C swings or 45C/50C thresholds.
  services.smartd = {
    enable = true;
    autodetect = true;
    defaults.autodetected = "-a -o on -S on -n standby,q -s (S/../.././02|L/../../6/03) -W 4,45,50";
  };

  environment.systemPackages = with pkgs; [
    btrfs-progs
    ethtool
    hdparm
    htop
    iotop
    ipmitool
    lm_sensors
    nasLock
    nasUnlock
    pciutils
    rsync
    smartmontools
    tmux
  ];
}
