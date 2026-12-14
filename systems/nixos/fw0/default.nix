# Host configuration for `fw0` — Home High-Performance VPP 26.10 + linux-cp + FRR Router.
# Drop-in replacement for the Ubiquiti EdgeRouter 4 (`fw0` at 192.168.50.1) on Intel X710:
#   - 10GbE Jumbo MTU 9000 across LAN (192.168.1.0/24), DMZ (192.168.10.0/24), MGMT (192.168.50.0/24)
#   - Orange España NEBA Local VLAN 20 IPv4-only IPoE (P-bit=0, 600s lease, 940mbit GPON CAKE)
#   - VPP nat44-ed + hairpin port-forwards + stateful zone ACLs + road-warrior wg0 (:39282)
#   - FRRouting in netns:dataplane (AS4242421902 iBGP to Ginernet `edge` over Tailscale+GRE,
#     plus Cilium Kubernetes BGP AS64512 <-> AS65000 on 192.168.10.14/.15/.21)
#   - LUKS2 + Lanzaboote UEFI Secure Boot + stage-1 initrd SSH (:2222)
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
in
{
  imports = [
    ./disko.nix
    ./hardware.nix
    ../../../modules/nixos/secure-boot.nix
    ../../../modules/nixos/vpp-dataplane.nix
    ../../../modules/nixos/tailscale-ibgp.nix
    ../../../modules/nixos/home-router-services.nix
  ];

  networking.hostName = hostname;
  time.timeZone = "Europe/Madrid";

  warnings = lib.optional (!hasSopsFile) ''
    systems/nixos/fw0/secrets.sops.yaml does not exist yet; create it with
    `sops systems/nixos/fw0/secrets.sops.yaml` (keys: wg0_private_key,
    wg0_damia_iphone_psk, cloudflare_ddns_token, tailscale_auth_key) before cutover.
  '';

  # Runtime secrets decrypted by sops-nix into /run/secrets/* (never stored in /nix/store).
  sops = lib.mkIf hasSopsFile {
    defaultSopsFile = ./secrets.sops.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets = {
      wg0_private_key = { };
      wg0_damia_iphone_psk = { };
      cloudflare_ddns_token = { };
      tailscale_auth_key = { };
    };
  };

  services.vppRouter = {
    enable = true;
    # Switch to "avf" to use VPP native Intel AVF (SR-IOV VF) instead of DPDK PF binding.
    driverMode = "dpdk";
    hugepages2MB = 2048; # 4 GiB

    cpu = {
      mainCore = 0;
      workerCores = [
        1
        2
        3
      ];
      # Populate with worker cores + their SMT hyperthread siblings from `lscpu -e` once racked,
      # e.g. [ 1 2 3 5 6 7 ] on a 4C/8T CPU so SMT never evicts VPP's hot L1/L2 caches.
      isolatedCpus = [ ];
      rxMode = "adaptive";
    };

    memory = {
      mainHeapSize = "1536M";
      statsegSize = "512M";
    };

    buffers = {
      buffersPerNuma = 65536;
      # Single contiguous buffer for Jumbo MTU 9000 across LAN/DMZ/MGMT
      dataSize = 16384;
    };

    loopbacks.loop0 = {
      instance = 0;
      hostIf = "loop0";
      vrf = "vrf-dn42";
      addresses = [
        "172.20.195.162/32"
        "fd18:a623:e3a5::2/128"
      ];
    };

    # Replace PCI BDFs below with `lspci -D | grep X710` on target bare-metal hardware.
    # For an X710-DA2 10GbE switch trunk, consolidate into one port with `vlans = { ... }`.
    interfaces = {
      lan = {
        pciAddress = "0000:01:00.0";
        kernelFallbackDriver = "i40e";
        vppName = "TenGigabitEthernet1/0/0";
        hostIf = "lan0";
        mtu = 9000;
        numRxQueues = 3;
        disableFlowDirector = true;
        addresses = [
          "192.168.1.1/24"
          "fd18:a623:e3a5:1::1/64"
        ];
      };
      dmz = {
        pciAddress = "0000:01:00.1";
        kernelFallbackDriver = "i40e";
        vppName = "TenGigabitEthernet1/0/1";
        hostIf = "dmz0";
        mtu = 9000;
        numRxQueues = 3;
        disableFlowDirector = true;
        addresses = [
          "192.168.10.1/24"
          "fd18:a623:e3a5:10::1/64"
        ];
      };
      mgmt = {
        pciAddress = "0000:01:00.2";
        kernelFallbackDriver = "i40e";
        vppName = "TenGigabitEthernet1/0/2";
        hostIf = "mgmt0";
        mtu = 9000;
        numRxQueues = 1;
        disableFlowDirector = true;
        addresses = [
          "192.168.50.1/24"
        ];
      };
    };

    # Multi-queue virtio tapv2 interfaces connecting VPP to default-netns services:
    #   - tap0 (`vpp-host0`): default-VRF Tailscale subnet router & host management
    #   - tap1 (`vpp-wan0`):  Orange NEBA VLAN 20 + CAKE SQM edge shunt
    #   - tap2 (`vpp-dn42`):  dedicated `vrf-dn42` (table 42) transit to `gre-ibgp0`
    taps = {
      host = {
        id = 0;
        hostIf = "vpp-host0";
        lcpMirror = true;
        lcpHostIf = "host0";
        mtu = 1500;
        gso = false;
        vppAddresses = [
          "10.255.255.1/31"
          "fd18:a623:e3a5:ffff::1/127"
        ];
        hostAddresses = [
          "10.255.255.0/31"
          "fd18:a623:e3a5:ffff::0/127"
        ];
        hostRoutes = [
          "192.168.1.0/24 via 10.255.255.1 dev vpp-host0"
          "192.168.10.0/24 via 10.255.255.1 dev vpp-host0"
          "192.168.50.0/24 via 10.255.255.1 dev vpp-host0"
          "192.168.80.0/24 via 10.255.255.1 dev vpp-host0"
          "192.168.3.0/24 via 10.255.255.1 dev vpp-host0"
        ];
        hostRoutes6 = [
          "fd18:a623:e3a5:1::/64 via fd18:a623:e3a5:ffff::1 dev vpp-host0"
          "fd18:a623:e3a5:10::/64 via fd18:a623:e3a5:ffff::1 dev vpp-host0"
        ];
      };

      wan = {
        id = 1;
        hostIf = "vpp-wan0";
        lcpMirror = true;
        lcpHostIf = "wan0";
        mtu = 1500;
        gso = false;
        vppAddresses = [ "169.254.254.1/31" ];
        hostAddresses = [ "169.254.254.0/31" ];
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
          "172.20.195.162/32 via 169.254.253.1 dev vpp-dn42"
          "172.20.195.176/28 via 169.254.253.1 dev vpp-dn42"
          "192.168.1.0/24 via 169.254.253.1 dev vpp-dn42"
          "192.168.10.0/24 via 169.254.253.1 dev vpp-dn42"
          "192.168.50.0/24 via 169.254.253.1 dev vpp-dn42"
          "192.168.80.0/24 via 169.254.253.1 dev vpp-dn42"
          "192.168.3.0/24 via 169.254.253.1 dev vpp-dn42"
        ];
        hostRoutes6 = [
          "fd18:a623:e3a5::2/128 via fd18:a623:e3a5:fffd::1 dev vpp-dn42"
          "fd18:a623:e3a5:1::/64 via fd18:a623:e3a5:fffd::1 dev vpp-dn42"
          "fd18:a623:e3a5:10::/64 via fd18:a623:e3a5:fffd::1 dev vpp-dn42"
        ];
      };
    };

    staticRoutes = [
      # Default IPv4 Internet via Orange NEBA CAKE shunt (`tap1`)
      {
        prefix = "0.0.0.0/0";
        via = "169.254.254.0";
        interface = "tap1";
      }
      # Tailscale CGNAT via `vpp-host0` (`tap0`) in default VRF
      {
        prefix = "100.64.0.0/10";
        via = "10.255.255.0";
        interface = "tap0";
      }
      # Reach `edge` CAFEINA loopback inside `vrf-dn42` (table 42) via dedicated `tap2` (`vpp-dn42`)
      {
        table = 42;
        prefix = "172.20.195.161/32";
        via = "169.254.253.0";
        interface = "tap2";
      }
      {
        table = 42;
        prefix = "fd18:a623:e3a5::1/128";
        via = "fd18:a623:e3a5:fffd::0";
        interface = "tap2";
      }
      # Inter-VRF route leaking (default table 0 -> vrf-dn42 table 42) so home LAN/DMZ reach DN42
      {
        table = 0;
        prefix = "172.20.0.0/14";
        lookupInTable = 42;
      }
      {
        table = 0;
        prefix = "172.31.0.0/16";
        lookupInTable = 42;
      }
      {
        table = 0;
        prefix = "10.100.0.0/14";
        lookupInTable = 42;
      }
      {
        table = 0;
        prefix = "10.127.0.0/16";
        lookupInTable = 42;
      }
      {
        table = 0;
        prefix = "fd00::/8";
        lookupInTable = 42;
      }
      # Return inter-VRF route leaking (vrf-dn42 table 42 -> default table 0) for home LAN/DMZ/MGMT/wg0
      {
        table = 42;
        prefix = "192.168.1.0/24";
        lookupInTable = 0;
      }
      {
        table = 42;
        prefix = "192.168.10.0/24";
        lookupInTable = 0;
      }
      {
        table = 42;
        prefix = "192.168.50.0/24";
        lookupInTable = 0;
      }
      {
        table = 42;
        prefix = "192.168.80.0/24";
        lookupInTable = 0;
      }
      {
        table = 42;
        prefix = "192.168.3.0/24";
        lookupInTable = 0;
      }
      {
        table = 42;
        prefix = "fd18:a623:e3a5:1::/64";
        lookupInTable = 0;
      }
      {
        table = 42;
        prefix = "fd18:a623:e3a5:10::/64";
        lookupInTable = 0;
      }
    ];

    netnsRoutes = [
      "default via 169.254.254.0 dev wan0"
      "100.64.0.0/10 via 10.255.255.0 dev host0"
      "172.20.195.161/32 via 169.254.253.0 dev dn42-ibgp0 table 42"
    ];
    netnsRoutes6 = [
      "fd18:a623:e3a5::1/128 via fd18:a623:e3a5:fffd::0 dev dn42-ibgp0 table 42"
    ];

    mssClamps = [
      {
        interface = "tap1";
        ip4Mss = 1460;
      }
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

    # VPP NAT44-ED + exact ER-4 port-forwards with automatic inside-to-inside hairpinning
    nat44 = {
      enable = true;
      interfaceAddresses = [ "tap1" ];
      insideInterfaces = [
        "TenGigabitEthernet1/0/0"
        "TenGigabitEthernet1/0/1"
        "TenGigabitEthernet1/0/2"
      ];
      outsideInterfaces = [ "tap1" ];
      portForwards = [
        {
          description = "http (Cilium Envoy Gateway)";
          protocol = "tcp";
          externalInterface = "tap1";
          externalPort = 80;
          localAddress = "192.168.10.200";
          localPort = 80;
        }
        {
          description = "https + HTTP/3 QUIC (Cilium Envoy Gateway)";
          protocol = "tcp_udp";
          externalInterface = "tap1";
          externalPort = 443;
          localAddress = "192.168.10.200";
          localPort = 443;
        }
        {
          description = "vlmcsd";
          protocol = "tcp";
          externalInterface = "tap1";
          externalPort = 1688;
          localAddress = "192.168.10.202";
          localPort = 1688;
        }
        {
          description = "qb (BitTorrent)";
          protocol = "tcp_udp";
          externalInterface = "tap1";
          externalPort = 50413;
          localAddress = "192.168.10.206";
          localPort = 50413;
        }
      ];
    };

    # 1-for-1 migration of ER-4 `wg0` (:39282, 192.168.80.1/24 + 192.168.3.0/24 site-to-site)
    # Public keys are preserved verbatim so zero mobile/remote clients need reconfiguration.
    wireguardTunnels.wg0 = {
      listenPort = 39282;
      privateKeyFile =
        if hasSopsFile then config.sops.secrets.wg0_private_key.path else "/run/secrets/wg0_private_key";
      srcAddress = "169.254.254.1";
      hostIf = "wg0";
      lcpTun = true;
      mtu = 1420;
      addresses = [ "192.168.80.1/24" ];
      peers = [
        {
          description = "damia-iphone";
          publicKey = "7KhXFquGMpmWLyTQKQgQfOgYoZNFIuBZqmNOtXlvBTA=";
          presharedKeyFile =
            if hasSopsFile then
              config.sops.secrets.wg0_damia_iphone_psk.path
            else
              "/run/secrets/wg0_damia_iphone_psk";
          allowedIps = [ "192.168.80.5/32" ];
        }
        {
          description = "Monica-macbook";
          publicKey = "Trt42i0NQrJvKVZGlQGPHeBhuqaWWQpE7Nv30b2Mfkc=";
          allowedIps = [ "192.168.80.6/32" ];
        }
        {
          description = "monica-iphone";
          publicKey = "BKoqd/3lFkAWuOIXt9Q1FraXQOp8dpTPk9jZIGHCUUo=";
          allowedIps = [ "192.168.80.7/32" ];
        }
        {
          description = "agus-iphone";
          publicKey = "45lPWRbE5800a/PaYVqqQ7j51ulccJUIDUU9T+a+sjc=";
          allowedIps = [ "192.168.80.8/32" ];
        }
        {
          description = "rpi-artemis";
          publicKey = "Lf2IErIuGUa07Duw0wPFrKYDbAAny2IW2cGOUgHiZg4=";
          allowedIps = [
            "192.168.80.9/32"
            "192.168.3.0/24"
          ];
        }
        {
          description = "david";
          publicKey = "JCOgQQW57iWa0D1s3n57xh/UCNwzIkc2AlVwylEt8S0=";
          allowedIps = [ "192.168.80.10/32" ];
        }
      ];
    };

    # Zone-based stateful VPP ACLs replicating ER-4 DMZ-IN & MGMT-IN isolation
    extraPostStartScript = ''
      # Allow LAN & wg0 to initiate everywhere (permit+reflect creates stateful return session)
      # Block DMZ (192.168.10.0/24) from initiating lateral traffic into LAN (192.168.1.0/24) or MGMT (192.168.50.0/24)
      ${vpp} set acl-plugin acl permit+reflect src 192.168.1.0/24 dst 0.0.0.0/0, permit+reflect src fd18:a623:e3a5:1::/64 dst ::/0
      ${vpp} set acl-plugin acl permit src 192.168.10.0/24 dst 192.168.10.1/32, deny src 192.168.10.0/24 dst 192.168.1.0/24, deny src 192.168.10.0/24 dst 192.168.50.0/24, permit+reflect src 192.168.10.0/24 dst 0.0.0.0/0, permit+reflect src fd18:a623:e3a5:10::/64 dst ::/0
      ${vpp} set acl-plugin acl permit src 192.168.50.0/24 dst 192.168.50.1/32, deny src 192.168.50.0/24 dst 0.0.0.0/0

      ${vpp} set acl-plugin interface TenGigabitEthernet1/0/0 input acl 0
      ${vpp} set acl-plugin interface TenGigabitEthernet1/0/1 input acl 1
      ${vpp} set acl-plugin interface TenGigabitEthernet1/0/2 input acl 2

      # Route 192.168.3.0/24 site-to-site subnet via VPP wg0 (rpi-artemis)
      ${vpp} ip route add 192.168.3.0/24 via wg0 || true

      # Policy rules in Linux `netns: dataplane` so Unbound (`.dn42` split DNS) resolves
      # DN42 anycast servers (`172.20.0.53`, `fd42:d42:d42:54::1`) via `vrf-dn42` (table 42).
      ${pkgs.iproute2}/bin/ip -n dataplane rule replace priority 100 to 172.20.0.0/14 lookup 42 || true
      ${pkgs.iproute2}/bin/ip -n dataplane rule replace priority 101 to 172.31.0.0/16 lookup 42 || true
      ${pkgs.iproute2}/bin/ip -n dataplane rule replace priority 102 to 10.100.0.0/14 lookup 42 || true
      ${pkgs.iproute2}/bin/ip -n dataplane rule replace priority 103 to 10.127.0.0/16 lookup 42 || true
      ${pkgs.iproute2}/bin/ip -n dataplane -6 rule replace priority 90 to fd18:a623:e3a5:1::/64 lookup main || true
      ${pkgs.iproute2}/bin/ip -n dataplane -6 rule replace priority 91 to fd18:a623:e3a5:10::/64 lookup main || true
      ${pkgs.iproute2}/bin/ip -n dataplane -6 rule replace priority 100 to fd00::/8 lookup 42 || true
    '';
  };

  services.cafeinaBackbone = {
    enable = true;
    asn = 4242421902;
    routerId = "172.20.195.162";
    peerLoopbackIpv6 = "fd18:a623:e3a5::1";
    peerDescription = "ginernet-edge-ibgp";
    peerTailscaleHostname = "edge";
    tailscaleAuthKeyFile = if hasSopsFile then config.sops.secrets.tailscale_auth_key.path else null;
    tailscaleAdvertiseRoutes = [
      "192.168.1.0/24"
      "192.168.10.0/24"
      "192.168.50.0/24"
    ];
    udpGroInterface = "wan.20";
    greLocalIpv4 = "172.20.195.191/31";
    grePeerIpv4 = "172.20.195.190";
    greLocalIpv6 = "fd18:a623:e3a5:fffe::2/127";
    grePeerIpv6 = "fd18:a623:e3a5:fffe::1";
    greForwardIpv4 = [
      "172.20.195.161/32"
      "172.20.0.0/14"
      "172.31.0.0/16"
      "10.100.0.0/14"
      "10.127.0.0/16"
    ];
    greForwardIpv6 = [
      "fd18:a623:e3a5::1/128"
      "fd00::/8"
    ];
  };

  services.homeRouter = {
    enable = true;
    wan = {
      mode = "kernel-neba-cake";
      # Prefer onboard 1G/2.5G RJ45 NIC for homologated NEBA ONT (avoids OEM SFP-GE-T SGMII quirk on X710)
      parentInterface = "eno1";
      vlanId = 20;
      vlanInterface = "wan.20";
      lteStandbyVlanId = 21;
      dhcpHostname = "fw0";
      # Uncomment during ER-4 cutover for instant 600s Orange NEBA lease handoff without 10-min wait:
      # macAddress = "74:ac:b9:43:1e:cd";
      ipv6Enable = false;
      cake = {
        enable = true;
        egressBandwidth = "940mbit";
        ingressBandwidth = "940mbit";
      };
    };

    ciliumBgp = {
      enable = true;
      localAs = 64512;
      remoteAs = 65000;
      neighbors = [
        "192.168.10.14"
        "192.168.10.15"
        "192.168.10.21"
      ];
    };

    ddns = {
      enable = true;
      domains = [ "home.cafeina.me" ];
      apiTokenFile = if hasSopsFile then config.sops.secrets.cloudflare_ddns_token.path else null;
    };
  };

  # Add your SSH public key(s) below before running `nixos-anywhere`.
  # Authorizes stage-2 SSH (both OOB and dataplane netns) and stage-1 initrd LUKS unlock (:2222).
  users.users.${user.username}.openssh.authorizedKeys.keys = [
    # "ssh-ed25519 AAAA... dpoquet@macbook"
  ];
}
