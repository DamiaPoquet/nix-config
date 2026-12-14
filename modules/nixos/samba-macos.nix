# Multi-user macOS-optimized SMB3 server (vfs_fruit + streams_xattr + dynamic
# Avahi Bonjour discovery + ZFS shadow copies) gated on encrypted ZFS mountpoints.
{
  pkgs,
  user,
  ...
}:
let
  mkPrivateShare =
    {
      username,
      group,
    }:
    {
      "path" = "/srv/users/${username}";
      "browseable" = "yes";
      "read only" = "no";
      "guest ok" = "no";
      "valid users" = username;
      "force user" = username;
      "force group" = group;
      "create mask" = "0600";
      "force create mode" = "0600";
      "directory mask" = "0700";
      "force directory mode" = "0700";
      "vfs objects" = "shadow_copy2 catia fruit streams_xattr";
      "shadow:snapdir" = ".zfs/snapshot";
      "shadow:sort" = "desc";
      "shadow:format" = "autosnap_%Y-%m-%d_%H:%M:%S_hourly";
      "shadow:localtime" = "yes";
    };
in
{
  users = {
    groups = {
      smbusers.gid = 2000;
      mmartinez.gid = 2001;
    };

    users = {
      ${user.username} = {
        uid = 1000;
        extraGroups = [ "smbusers" ];
      };

      # SMB-only account: deterministic UID/GID so ZFS dataset ownership survives
      # OS SSD reinstalls; no home dir on OS SSD, no sudo/wheel, and nologin shell.
      mmartinez = {
        isNormalUser = true;
        uid = 2001;
        group = "mmartinez";
        extraGroups = [ "smbusers" ];
        createHome = false;
        home = "/var/empty";
        useDefaultShell = false;
        shell = pkgs.shadow;
      };
    };
  };

  # Explicitly restrict SSH logins to the primary admin user (`dpoquet`).
  services.openssh.settings.AllowUsers = [ user.username ];

  services.samba = {
    enable = true;
    # Includes Avahi mDNS support so smbd dynamically advertises _smb._tcp and
    # _device-info._tcp in macOS Finder only when running.
    package = pkgs.samba4Full;
    openFirewall = false;
    nmbd.enable = false;
    winbindd.enable = false;

    settings = {
      global = {
        "workgroup" = "WORKGROUP";
        "server string" = "NixOS NAS";
        "security" = "user";
        "map to guest" = "never";
        "server min protocol" = "SMB3";

        # Disable unused printing subsystem
        "load printers" = "no";
        "printing" = "bsd";
        "printcap name" = "/dev/null";
        "disable spoolss" = "yes";

        # Async I/O & macOS AAPL / Finder xattr acceleration (backed by ZFS xattr=sa)
        "ea support" = "yes";
        "aio read size" = "1";
        "aio write size" = "1";
        "vfs objects" = "catia fruit streams_xattr";
        "fruit:aapl" = "yes";
        "fruit:metadata" = "stream";
        "fruit:model" = "MacSamba";
        "fruit:posix_rename" = "yes";
        "fruit:veto_appledouble" = "no";
        "fruit:nfs_aces" = "no";
        "fruit:zero_file_id" = "yes";
        "fruit:wipe_intentionally_left_blank_rfork" = "yes";
        "fruit:delete_empty_adfiles" = "yes";
      };

      Shared = {
        "path" = "/srv/shares";
        "browseable" = "yes";
        "read only" = "no";
        "guest ok" = "no";
        "valid users" = "@smbusers";
        "force group" = "smbusers";
        "create mask" = "0660";
        "force create mode" = "0660";
        "directory mask" = "2770";
        "force directory mode" = "2770";
        "vfs objects" = "shadow_copy2 catia fruit streams_xattr";
        "shadow:snapdir" = ".zfs/snapshot";
        "shadow:sort" = "desc";
        "shadow:format" = "autosnap_%Y-%m-%d_%H:%M:%S_hourly";
        "shadow:localtime" = "yes";
      };

      ${user.username} = mkPrivateShare {
        username = user.username;
        group = "users";
      };

      mmartinez = mkPrivateShare {
        username = "mmartinez";
        group = "mmartinez";
      };
    };
  };

  # Open only modern SMB3 TCP/445 (skip legacy NetBIOS 137/138/139).
  networking.firewall.allowedTCPPorts = [ 445 ];

  # Do not start smbd (or advertise Bonjour shares) while `tank` datasets are locked/unmounted.
  systemd.services.samba-smbd.unitConfig = {
    ConditionPathIsMountPoint = [
      "/srv/shares"
      "/srv/users/${user.username}"
      "/srv/users/mmartinez"
    ];
  };
}
