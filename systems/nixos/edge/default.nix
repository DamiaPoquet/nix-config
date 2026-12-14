# Host configuration for `edge` — Ginernet Madrid VPP 26.10 + linux-cp + FRR DN42 Edge Router.
# Target VPS: 2 vCPU / 4 GB RAM / 10 GB NVMe (AMD EPYC/Ryzen, 5 Gbps virtio-net)
#             in Ginernet Cloud VDC `cafeina-net` (vdc-1644, Madrid, 2a03:c7c0:0345::/48).
#
# Runs the exact same FD.io VPP 26.10 + linux-cp (netns: dataplane) + FRR stack as `fw0`:
#   - Owns Proxmox KVM virtio-net via `uio_pci_generic` + `adaptive` RX + dead-man rollback watchdog
#   - Terminates all DN42 AS4242421902 (CAFEINA) WireGuard peers natively in VPP (`lcp ... tun`)
#   - Validates DN42 ROAs via `pkgs.stayrtr` + FRR `bgpd -M rpki`
#   - Speaks RFC 8950 MP-eBGP to DN42 and MP-iBGP + 300ms BFD to `fw0` over Tailscale + GRE
{
  config,
  hostname,
  lib,
  pkgs,
  user,
  ...
}:
let
  vpp = "${pkgs.vpp}/bin/vppctl";
  hasSopsFile = builtins.pathExists ./secrets.sops.yaml;

  # Live Ginernet `cafeina-net` (vdc-1644, vpsId: 2108) public addressing verified on host
  ginernetMac = "bc:24:11:03:7a:15";
  ginernetIpv4 = "185.47.129.160";
  ginernetIpv4Prefix = 24;
  ginernetIpv4Gateway = "185.47.129.1";
  ginernetIpv6 = "2a03:c7c0:0345:0001:def::1";
  ginernetIpv6Prefix = 32;
  ginernetIpv6Gateway = "2a03:c7c0::1";
in
{
  imports = [
    ./disko.nix
    ./hardware.nix
    ../../../modules/nixos/vpp-dataplane.nix
    ../../../modules/nixos/tailscale-ibgp.nix
    ../../../modules/nixos/dn42-edge-services.nix
  ];

  networking.hostName = hostname;
  time.timeZone = "Europe/Madrid";

  # Hybrid BIOS (EF02) + UEFI Removable (EF00) GRUB for Proxmox SeaBIOS/OVMF unattended boot.
  boot.loader = {
    systemd-boot.enable = lib.mkForce false;
    efi.canTouchEfiVariables = lib.mkForce false;
    grub = {
      enable = true;
      efiSupport = true;
      efiInstallAsRemovable = true;
      configurationLimit = 3;
    };
  };

  # Tune GC retention for the 10 GB NVMe cloud disk (build updates remotely via --build-host).
  nix.gc.options = lib.mkForce "--delete-older-than 3d";
  nix.settings.min-free = 1073741824;

  # Required for Ginernet Manager health, shutdown, and KeepAlive visibility.
  services.qemuGuest.enable = true;

  # Pin Ginernet's dynamically learned IPv6 gateway MAC as PERMANENT in netns:dataplane
  # (synced to VPP as Static via linux-nl) so Linux NDP probe timeouts never evict
  # 2a03:c7c0::1 from VPP while IPv6 WireGuard traffic flows directly in dataplane.
  # Automatically re-learns if the gateway MAC ever changes (self-healing).
  systemd.services.ginernet-ipv6-ndp-keepalive = {
    description = "Pin and health-check Ginernet IPv6 gateway NDP entry in dataplane netns";
    after = [ "vpp.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "ginernet-ipv6-ndp-keepalive" ''
        set -euo pipefail
        GW="${ginernetIpv6Gateway}"
        IP="${pkgs.iproute2}/bin/ip"
        PING="${pkgs.iputils}/bin/ping"
        VPP="${pkgs.vpp}/bin/vppctl"

        if "$IP" -n dataplane -6 neigh show "$GW" dev wan0 | ${pkgs.gnugrep}/bin/grep -q "PERMANENT"; then
          if "$IP" netns exec dataplane "$PING" -6 -c 1 -W 2 "$GW" >/dev/null 2>&1; then
            exit 0
          fi
          "$IP" -n dataplane -6 neigh del "$GW" dev wan0 || true
        fi

        "$IP" netns exec dataplane "$PING" -6 -c 2 -W 2 "$GW" >/dev/null 2>&1 || true
        MAC="$("$VPP" show ip6 neighbors GigabitEthernet0/12/0 | ${pkgs.gawk}/bin/awk -v gw="$GW" '$2 == gw { print $4; exit }')"
        if [ -z "$MAC" ]; then
          MAC="$("$IP" -n dataplane -6 neigh show "$GW" dev wan0 | ${pkgs.gawk}/bin/awk '/lladdr/ { print $3; exit }')"
        fi
        if [ -n "$MAC" ]; then
          "$IP" -n dataplane -6 neigh replace "$GW" lladdr "$MAC" dev wan0 nud permanent
        fi
      '';
    };
  };
  systemd.timers.ginernet-ipv6-ndp-keepalive = {
    description = "Periodic Ginernet IPv6 gateway NDP health-check (60s)";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5s";
      OnUnitActiveSec = "60s";
      AccuracySec = "5s";
      Unit = "ginernet-ipv6-ndp-keepalive.service";
    };
  };

  # Cloud router hardening: no mDNS; passwordless wheel sudo for key-only SSH administration
  services.avahi.enable = lib.mkForce false;
  security.sudo.wheelNeedsPassword = false;

  networking.nameservers = [
    "1.1.1.1"
    "2606:4700:4700::1111"
  ];

  # Fallback systemd-networkd config used ONLY if VPP is stopped or triggers the dead-man rollback.
  systemd.network = {
    enable = true;
    networks."10-ginernet-fallback" = {
      matchConfig.MACAddress = ginernetMac;
      address = [
        "${ginernetIpv4}/${toString ginernetIpv4Prefix}"
        "${ginernetIpv6}/${toString ginernetIpv6Prefix}"
      ];
      routes = [
        { Gateway = ginernetIpv4Gateway; }
        {
          Gateway = ginernetIpv6Gateway;
          GatewayOnLink = true;
        }
      ];
      networkConfig = {
        DNS = [
          "2606:4700:4700::1111"
          "1.1.1.1"
        ];
        IPv6AcceptRA = false;
      };
    };
  };

  warnings = lib.optional (!hasSopsFile) ''
    systems/nixos/edge/secrets.sops.yaml does not exist yet; create it with
    `sops systems/nixos/edge/secrets.sops.yaml` (keys: dn42_wg_private_key,
    tailscale_auth_key) before deploying `edge`.
  '';

  # Runtime secrets decrypted by sops-nix into /run/secrets/* (never stored in /nix/store).
  sops = lib.mkIf hasSopsFile {
    defaultSopsFile = ./secrets.sops.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets = {
      dn42_wg_private_key = { };
      dn42_routedbits_psk = { };
      tailscale_auth_key = { };
    };
  };

  services.vppRouter = {
    enable = true;
    # VPP native PCI virtio driver over vfio-pci (noiommu): zero DPDK mempool overhead, full MSI-X
    driverMode = "virtio-native";
    # Single-NIC remote VPS anti-lockout watchdog: rolls back to kernel virtio-pci if gateway fails
    enableRollbackWatchdog = true;
    watchdogGateway = ginernetIpv4Gateway;

    # 1 GiB of 2 MiB hugepages (out of 4 GB RAM), leaving 3 GiB for Linux, FRR, StayRTR & Tailscale
    hugepages2MB = 512;

    cpu = {
      mainCore = 0;
      workerCores = [ 1 ];
      # uio_pci_generic on KVM virtio-net does not support interrupt/adaptive RX; pollSleepUsec=100 keeps idle CPU low
      rxMode = "polling";
      pollSleepUsec = 100;
    };

    memory = {
      mainHeapSize = "512M";
      statsegSize = "128M";
    };

    buffers = {
      buffersPerNuma = 16384;
      dataSize = 2048;
    };

    loopbacks.loop0 = {
      instance = 0;
      hostIf = "loop0";
      vrf = "vrf-dn42";
      addresses = [
        "172.20.195.161/32"
        "fd18:a623:e3a5::1/128"
      ];
    };

    # Proxmox KVM primary virtio-net NIC (typically 0000:00:12.0 / ens18; confirm via `lspci`)
    interfaces.wan = {
      pciAddress = "0000:00:12.0";
      kernelFallbackDriver = "virtio-pci";
      vppName = "GigabitEthernet0/12/0";
      hostIf = "wan0";
      mtu = 1500;
      numRxQueues = 1;
      addresses = [
        "${ginernetIpv4}/${toString ginernetIpv4Prefix}"
        "${ginernetIpv6}/${toString ginernetIpv6Prefix}"
      ];
    };

    # Multi-queue virtio tapv2 interfaces bridging VPP to default-netns services:
    #   - tap0 (`vpp-host0`): default-VRF Internet egress + Tailscale underlay (`100.64.0.0/10`)
    #   - tap2 (`vpp-dn42`):  dedicated `vrf-dn42` (table 42) transit to `gre-ibgp0` (zero DN42 in table 0)
    taps = {
      host = {
        id = 0;
        hostIf = "vpp-host0";
        lcpMirror = true;
        lcpHostIf = "host0";
        mtu = 1500;
        # Must match GigabitEthernet0/12/0 (`gso-enabled 0`); GSO on tap0 causes VPP tx drops.
        gso = false;
        # Use RFC 1918 (10.255.255.0/31) instead of RFC 3927 link-local (169.254/16):
        # Tailscale's netmon ignores link-local-only interfaces as non-routable (UDP: false),
        # which prevents direct P2P endpoint discovery and forces DERP relays.
        vppAddresses = [ "10.255.255.1/31" ];
        hostAddresses = [ "10.255.255.0/31" ];
        hostRoutes = [
          "default via 10.255.255.1 dev vpp-host0"
        ];
        # Intentionally omit a host-netns IPv6 default route (vpp-host0 has no public IPv6)
        # so Tailscale STUN & exit-node clients use IPv4 directly with 0ms Happy Eyeballs.
        hostRoutes6 = [ ];
      };

      dn42 = {
        id = 2;
        hostIf = "vpp-dn42";
        lcpMirror = true;
        lcpHostIf = "dn42-ibgp0";
        vrf = "vrf-dn42";
        hostVrf = "vrf-dn42";
        mtu = 1500;
        gso = false;
        vppAddresses = [
          "169.254.253.1/31"
          "fd18:a623:e3a5:fffd::1/127"
        ];
        hostAddresses = [
          "169.254.253.0/31"
          "fd18:a623:e3a5:fffd::0/127"
        ];
        hostRoutes = [
          "172.20.195.161/32 via 169.254.253.1 dev vpp-dn42"
          "172.20.0.0/14 via 169.254.253.1 dev vpp-dn42"
          "172.31.0.0/16 via 169.254.253.1 dev vpp-dn42"
          "10.100.0.0/14 via 169.254.253.1 dev vpp-dn42"
          "10.127.0.0/16 via 169.254.253.1 dev vpp-dn42"
        ];
        hostRoutes6 = [
          "fd18:a623:e3a5::1/128 via fd18:a623:e3a5:fffd::1 dev vpp-dn42"
          "fd00::/8 via fd18:a623:e3a5:fffd::1 dev vpp-dn42"
        ];
      };
    };

    staticRoutes = [
      {
        prefix = "0.0.0.0/0";
        via = ginernetIpv4Gateway;
        interface = "GigabitEthernet0/12/0";
      }
      {
        prefix = "::/0";
        via = ginernetIpv6Gateway;
        interface = "GigabitEthernet0/12/0";
      }
      {
        prefix = "100.64.0.0/10";
        via = "10.255.255.0";
        interface = "tap0";
      }
      # Reach `fw0` CAFEINA loopback inside `vrf-dn42` (table 42) via dedicated `tap2` (`vpp-dn42`)
      {
        table = 42;
        prefix = "172.20.195.162/32";
        via = "169.254.253.0";
        interface = "tap2";
      }
      {
        table = 42;
        prefix = "fd18:a623:e3a5::2/128";
        via = "fd18:a623:e3a5:fffd::0";
        interface = "tap2";
      }
    ];

    netnsRoutes = [
      "default via ${ginernetIpv4Gateway} dev wan0"
      "100.64.0.0/10 via 10.255.255.0 dev host0"
      "172.20.195.162/32 via 169.254.253.0 dev dn42-ibgp0 table 42"
    ];
    netnsRoutes6 = [
      "default via ${ginernetIpv6Gateway} dev wan0"
      "fd18:a623:e3a5::2/128 via fd18:a623:e3a5:fffd::0 dev dn42-ibgp0 table 42"
    ];

    # NAT44-ED on `edge` translates default-netns host traffic (tailscaled, stayrtr HTTPS fetch)
    # and port-forwards UDP :41641 straight to `tailscaled` for direct P2P to `fw0`!
    nat44 = {
      enable = true;
      maxSessions = 200000;
      translationHashBuckets = 65536;
      translationHashMemory = 67108864;
      interfaceAddresses = [ "GigabitEthernet0/12/0" ];
      insideInterfaces = [ "tap0" ];
      outsideInterfaces = [ "GigabitEthernet0/12/0" ];
      portForwards = [
        {
          description = "Tailscale direct P2P WireGuard (:41641/udp)";
          protocol = "udp";
          externalInterface = "GigabitEthernet0/12/0";
          externalPort = 41641;
          localAddress = "10.255.255.0";
          localPort = 41641;
        }
      ];
    };

    mssClamps = [
      {
        interface = "tap0";
        ip4Mss = 1356;
        ip6Mss = 1336;
      }
      {
        interface = "tap2";
        ip4Mss = 1356;
        ip6Mss = 1336;
      }
    ];

    # VPP stateful vector-speed WAN firewall (IPv4 + IPv6):
    #   ACL 0 (input):  permit+reflect ICMP/ICMPv6, SSH :22, Tailscale :41641/udp, DN42 WG :20000-20999/udp; deny rest
    #   ACL 1 (output): permit+reflect all outbound IPv4 + IPv6 so return packets for stayrtr/tailscaled/DNS pass
    extraPostStartScript = ''
      ${vpp} set acl-plugin acl \
        permit+reflect src 0.0.0.0/0 dst 0.0.0.0/0 proto 1, \
        permit+reflect src 0.0.0.0/0 dst 0.0.0.0/0 proto 6 dport 22, \
        permit+reflect src 0.0.0.0/0 dst 0.0.0.0/0 proto 17 dport 41641, \
        permit+reflect src 0.0.0.0/0 dst 0.0.0.0/0 proto 17 dport 20000-20999, \
        deny src 0.0.0.0/0 dst 0.0.0.0/0, \
        permit+reflect src ::/0 dst ::/0 proto 58, \
        permit+reflect src ::/0 dst ::/0 proto 6 dport 22, \
        permit+reflect src ::/0 dst ::/0 proto 17 dport 41641, \
        permit+reflect src ::/0 dst ::/0 proto 17 dport 20000-20999, \
        deny src ::/0 dst ::/0
      ${vpp} set acl-plugin acl \
        permit+reflect src 0.0.0.0/0 dst 0.0.0.0/0, \
        permit+reflect src ::/0 dst ::/0
      ${vpp} set acl-plugin interface GigabitEthernet0/12/0 input acl 0
      ${vpp} set acl-plugin interface GigabitEthernet0/12/0 output acl 1
    '';
  };

  services.cafeinaBackbone = {
    enable = true;
    asn = 4242421902;
    routerId = "172.20.195.161";
    peerLoopbackIpv6 = "fd18:a623:e3a5::2";
    peerDescription = "home-fw0-ibgp";
    peerTailscaleHostname = "fw0";
    tailscaleAdvertiseExitNode = true;
    tailscaleAuthKeyFile = if hasSopsFile then config.sops.secrets.tailscale_auth_key.path else null;
    udpGroInterface = "vpp-host0";
    greLocalIpv4 = "172.20.195.190/31";
    grePeerIpv4 = "172.20.195.191";
    greLocalIpv6 = "fd18:a623:e3a5:fffe::1/127";
    grePeerIpv6 = "fd18:a623:e3a5:fffe::2";
    greForwardIpv4 = [
      "172.20.195.162/32"
      "172.20.195.176/28"
      "192.168.1.0/24"
      "192.168.10.0/24"
      "192.168.50.0/24"
      "192.168.80.0/24"
      "192.168.3.0/24"
    ];
    greForwardIpv6 = [
      "fd18:a623:e3a5::2/128"
      "fd18:a623:e3a5:1::/64"
      "fd18:a623:e3a5:10::/64"
    ];
  };

  services.dn42Edge = {
    enable = true;
    asn = 4242421902;
    ownIpv4Prefix = "172.20.195.160/27";
    ownIpv6Prefix = "fd18:a623:e3a5::/48";
    wanIpv4Address = ginernetIpv4;
    wanIpv6Address = ginernetIpv6;
    wireguardPrivateKeyFile =
      if hasSopsFile then
        config.sops.secrets.dn42_wg_private_key.path
      else
        "/var/lib/vpp/dn42_wg_private_key";
    drainMode = false;

    # Declare your DN42 eBGP peers here; each entry automatically creates a VPP WireGuard TUN
    # (`dn42-<name>`) and an RFC 8950 link-local MP-eBGP neighbor in FRR with StayRTR RPKI filtering:
    peers = {
      routedbits = {
        asn = 4242420207;
        publicKey = "G0S6EdStrv1OnaTHZrVgKU+va0yqgqlqOGFqAu0f0W4=";
        presharedKeyFile =
          if hasSopsFile then
            config.sops.secrets.dn42_routedbits_psk.path
          else
            "/var/lib/vpp/dn42_routedbits_psk";
        endpointAddress = "2a01:7e02::f03c:94ff:fe25:2692";
        endpointPort = 51902;
        endpointIsIpv6 = true;
        listenPort = 20207;
        peerLinkLocal = "fe80::207";
        # Madrid-to-Madrid (~1.16 ms RTT, 5 Gbps Ginernet port, WireGuard PFS)
        latency = 1;
        bandwidth = 26;
        crypto = 34;
      };
      gload-fr1 = {
        asn = 4242423914;
        publicKey = "sLbzTRr2gfLFb24NPzDOpy8j09Y6zI+a7NkeVMdVSR8=";
        endpointAddress = "2a03:90c0:1d7::60";
        endpointPort = 20097;
        endpointIsIpv6 = true;
        listenPort = 20601;
        peerLinkLocal = "fe80::ade0";
        # Madrid-to-France (~24.1 ms RTT, 5 Gbps Ginernet port, WireGuard PFS)
        latency = 4;
        bandwidth = 26;
        crypto = 34;
      };
    };
  };

  # Authorize the dedicated Ginernet `edge` SSH keypair generated for provisioning
  users.users.${user.username} = {
    extraGroups = [ "vpp" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFNkHj4Ujkfv4uGtrNADRsNAmt0PUFg+Q3QCW//ENOVa ginernet-edge"
    ];
  };
}
