# Home Router Services for `fw0` (Orange España NEBA Local + Home LAN/DMZ/MGMT + Cilium FRR BGP).
# Complements `vpp-dataplane.nix` and `tailscale-ibgp.nix`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.homeRouter;
  vppNetns = config.services.vppRouter.netns;

  cakeScript = pkgs.writeShellScript "wan-sqm-cake" ''
    set -euo pipefail
    DEV="${cfg.wan.vlanInterface}"
    IFB="ifb4${lib.replaceStrings [ "." "-" ] [ "" "" ] cfg.wan.vlanInterface}"

    ${pkgs.kmod}/bin/modprobe sch_cake || true
    ${pkgs.kmod}/bin/modprobe ifb || true
    ${pkgs.kmod}/bin/modprobe act_mirred || true

    # Egress CAKE on Orange NEBA C-VLAN 20 (complies with CNMC NEBA Local §1.1/§2.1 upstream shaping)
    ${pkgs.iproute2}/bin/tc qdisc replace dev "$DEV" root cake \
      bandwidth ${cfg.wan.cake.egressBandwidth} \
      ${cfg.wan.cake.extraArgs} ack-filter

    # Ingress CAKE via IFB mirror
    ${pkgs.iproute2}/bin/ip link show dev "$IFB" >/dev/null 2>&1 || \
      ${pkgs.iproute2}/bin/ip link add name "$IFB" type ifb
    ${pkgs.iproute2}/bin/ip link set dev "$IFB" up

    ${pkgs.iproute2}/bin/tc qdisc replace dev "$DEV" handle ffff: ingress
    ${pkgs.iproute2}/bin/tc filter replace dev "$DEV" parent ffff: protocol all u32 match u32 0 0 \
      action mirred egress redirect dev "$IFB"
    ${pkgs.iproute2}/bin/tc qdisc replace dev "$IFB" root cake \
      bandwidth ${cfg.wan.cake.ingressBandwidth} \
      ${cfg.wan.cake.extraArgs} ingress
  '';

  ciliumNeighborsConfig = lib.concatMapStringsSep "\n" (peerIp: ''
    neighbor ${peerIp} peer-group CILIUM
  '') cfg.ciliumBgp.neighbors;
in
{
  options.services.homeRouter = {
    enable = lib.mkEnableOption "Home router services (Orange NEBA WAN + CAKE, Kea, Unbound, Cilium FRR BGP, DDNS, ROA NTP)";

    wan = {
      mode = lib.mkOption {
        type = lib.types.enum [
          "kernel-neba-cake"
          "vpp-direct"
        ];
        default = "kernel-neba-cake";
        description = "Terminate Orange NEBA VLAN 20 + CAKE SQM in default netns bridged via vpp-wan0, or directly inside VPP.";
      };

      parentInterface = lib.mkOption {
        type = lib.types.str;
        default = "eno1";
        description = "Physical interface connected to the homologated NEBA ONT 1000BASE-T UNI port.";
      };

      vlanId = lib.mkOption {
        type = lib.types.int;
        default = 20;
      };

      vlanInterface = lib.mkOption {
        type = lib.types.str;
        default = "wan.20";
      };

      lteStandbyVlanId = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = 21;
      };

      dhcpHostname = lib.mkOption {
        type = lib.types.str;
        default = "fw0";
      };

      macAddress = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional MAC clone (e.g. ER-4 eth3.20 MAC 74:ac:b9:43:1e:cd) for zero-wait 600s Orange NEBA BNG cutover.";
      };

      ipv6Enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Keep false on Orange España Public IPv4 lines (wire-verified IPv4-only Nokia 7750 SR BNG profile; enabling may trigger DS-Lite CG-NAT).";
      };

      vppTransitLocalIp = lib.mkOption {
        type = lib.types.str;
        default = "169.254.254.0";
      };

      vppTransitPeerIp = lib.mkOption {
        type = lib.types.str;
        default = "169.254.254.1";
      };

      vppForwardPorts = lib.mkOption {
        default = [
          {
            protocol = "tcp";
            port = 80;
          }
          {
            protocol = "tcp";
            port = 443;
          }
          {
            protocol = "udp";
            port = 443;
          }
          {
            protocol = "tcp";
            port = 1688;
          }
          {
            protocol = "udp";
            port = 39282;
          }
          {
            protocol = "tcp";
            port = 50413;
          }
          {
            protocol = "udp";
            port = 50413;
          }
        ];
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              protocol = lib.mkOption {
                type = lib.types.enum [
                  "tcp"
                  "udp"
                ];
              };
              port = lib.mkOption { type = lib.types.int; };
            };
          }
        );
        description = "Inbound WAN ports forwarded across vpp-wan0 into VPP nat44-ed / wg0 in kernel-neba-cake mode.";
      };

      cake = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
        };
        egressBandwidth = lib.mkOption {
          type = lib.types.str;
          default = "940mbit";
        };
        ingressBandwidth = lib.mkOption {
          type = lib.types.str;
          default = "940mbit";
        };
        extraArgs = lib.mkOption {
          type = lib.types.str;
          default = "diffserv4 triple-isolate nat wash overhead 42 mpu 68";
        };
      };
    };

    lanInterfaces = {
      lan = lib.mkOption {
        type = lib.types.str;
        default = "lan0";
      };
      dmz = lib.mkOption {
        type = lib.types.str;
        default = "dmz0";
      };
      mgmt = lib.mkOption {
        type = lib.types.str;
        default = "mgmt0";
      };
    };

    ciliumBgp = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
      localAs = lib.mkOption {
        type = lib.types.int;
        default = 64512;
      };
      remoteAs = lib.mkOption {
        type = lib.types.int;
        default = 65000;
      };
      neighbors = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "192.168.10.14"
          "192.168.10.15"
          "192.168.10.21"
        ];
      };
    };

    ddns = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
      domains = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "home.cafeina.me" ];
      };
      apiTokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Restrict Avahi strictly to trusted LAN LIP (never WAN or DN42)
    services.avahi.settings.server.allow-interfaces = [ cfg.lanInterfaces.lan ];

    # Real Instituto y Observatorio de la Armada (Spanish authoritative NTP, matching ER-4)
    services.chrony = {
      enable = true;
      servers = [
        "hora.roa.es"
        "minuto.roa.es"
      ];
    };

    # Orange España NEBA Local WAN (`VLAN 20`, strict 802.1p P-bit=0 per CNMC §2.1)
    systemd.network = lib.mkIf (cfg.wan.mode == "kernel-neba-cake") {
      enable = true;

      netdevs = {
        "10-wan20" = {
          netdevConfig = {
            Kind = "vlan";
            Name = cfg.wan.vlanInterface;
            MTUBytes = "1500";
          };
          vlanConfig = {
            Id = cfg.wan.vlanId;
            # CNMC NEBA Local §2.1: Telefónica OLT silently drops frames with 802.1p not in {0,3,5}!
            EgressQOSMaps = "0:0 1:0 2:0 3:0 4:0 5:0 6:0 7:0";
          };
        };
      }
      // lib.optionalAttrs (cfg.wan.lteStandbyVlanId != null) {
        "11-wan-lte" = {
          netdevConfig = {
            Kind = "vlan";
            Name = "wan.${toString cfg.wan.lteStandbyVlanId}";
            MTUBytes = "1500";
          };
          vlanConfig.Id = cfg.wan.lteStandbyVlanId;
        };
      };

      networks = {
        "10-wan-parent" = {
          matchConfig.Name = cfg.wan.parentInterface;
          linkConfig = {
            MTUBytes = "1508";
            RequiredForOnline = "carrier";
          }
          // lib.optionalAttrs (cfg.wan.macAddress != null) {
            MACAddress = cfg.wan.macAddress;
          };
          networkConfig = {
            VLAN = [
              cfg.wan.vlanInterface
            ]
            ++ lib.optional (cfg.wan.lteStandbyVlanId != null) "wan.${toString cfg.wan.lteStandbyVlanId}";
            LinkLocalAddressing = "no";
            IPv6AcceptRA = false;
          };
        };

        "20-orange-neba" = {
          matchConfig.Name = cfg.wan.vlanInterface;
          networkConfig = {
            DHCP = if cfg.wan.ipv6Enable then "yes" else "ipv4";
            LinkLocalAddressing = if cfg.wan.ipv6Enable then "ipv6" else "no";
            IPv6AcceptRA = cfg.wan.ipv6Enable;
          };
          dhcpV4Config = {
            Hostname = cfg.wan.dhcpHostname;
            SendHostname = true;
            UseDNS = false;
            UseNTP = false;
            RouteMetric = 100;
          };
          dhcpV6Config = lib.mkIf cfg.wan.ipv6Enable {
            PrefixDelegationHint = "::/56";
            UseDNS = false;
          };
        };
      };
    };

    systemd.services.wan-sqm-cake =
      lib.mkIf (cfg.wan.mode == "kernel-neba-cake" && cfg.wan.cake.enable)
        {
          description = "Orange NEBA GPON CAKE SQM (CNMC §1.1/§2.1 upstream shaping + IFB ingress)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${cakeScript}";
          };
        };

    # Default-netns nftables protecting Orange NEBA WAN + forwarding inbound ports into VPP `vpp-wan0`
    networking.nftables.tables.orange-neba-edge = lib.mkIf (cfg.wan.mode == "kernel-neba-cake") {
      family = "inet";
      content =
        let
          dnatRules = lib.concatMapStringsSep "\n" (
            p:
            "iifname \"${cfg.wan.vlanInterface}\" ${p.protocol} dport ${toString p.port} dnat ip to ${cfg.wan.vppTransitPeerIp}:${toString p.port}"
          ) cfg.wan.vppForwardPorts;
          fwdAcceptRules = lib.concatMapStringsSep "\n" (
            p:
            "iifname \"${cfg.wan.vlanInterface}\" oifname \"vpp-wan0\" ${p.protocol} dport ${toString p.port} accept"
          ) cfg.wan.vppForwardPorts;
        in
        ''
          chain input {
            type filter hook input priority filter; policy drop;
            iifname "lo" accept
            ct state established,related accept
            ct state invalid drop
            ip protocol icmp accept
            meta l4proto icmpv6 accept
            # Orange NEBA 600s DHCPv4 lease renewals (unicast + broadcast)
            iifname "${cfg.wan.vlanInterface}" udp sport 67 udp dport 68 accept
            # Tailscale direct P2P WireGuard traversal (:41641)
            iifname "${cfg.wan.vlanInterface}" udp dport 41641 accept
            # Allow host traffic over vpp-host0, vpp-dn42, vpp-wan0, gre-ibgp0, tailscale0
            iifname { "vpp-host0", "vpp-dn42", "vpp-wan0", "gre-ibgp0", "tailscale0" } accept
          }

          chain forward {
            type filter hook forward priority filter; policy drop;
            ct state established,related accept
            ct state invalid drop
            iifname "vpp-wan0" oifname "${cfg.wan.vlanInterface}" accept
            iifname "${cfg.wan.vlanInterface}" oifname "vpp-wan0" ip protocol icmp accept
            ${fwdAcceptRules}
            iifname { "vpp-host0", "vpp-dn42", "gre-ibgp0", "tailscale0" } oifname { "vpp-host0", "vpp-dn42", "gre-ibgp0", "tailscale0" } accept
          }

          chain prerouting {
            type nat hook prerouting priority dstnat; policy accept;
            ${dnatRules}
          }

          chain postrouting {
            type nat hook postrouting priority srcnat; policy accept;
            oifname "${cfg.wan.vlanInterface}" ip saddr 169.254.254.0/30 masquerade
          }
        '';
    };

    # Dedicated DN42 VRF on `fw0` (`table 42` in VPP + Linux `vrf-dn42` in both netnses)
    services.vppRouter.vrfs.vrf-dn42 = {
      tableId = 42;
      createInHostNetns = true;
    };

    # FRR policy for `fw0`: DN42 iBGP isolated in `vrf-dn42`, Cilium BGP isolated in default VRF
    services.cafeinaBackbone = {
      vrf = "vrf-dn42";
      vrfTableId = 42;
      ibgpInRouteMapV4 = "EDGE-IBGP-IN-V4";
      ibgpOutRouteMapV4 = "EDGE-IBGP-OUT-V4";
      ibgpInRouteMapV6 = "EDGE-IBGP-IN-V6";
      ibgpOutRouteMapV6 = "EDGE-IBGP-OUT-V6";

      extraFrrPreConfig = ''
        !
        ! Prefix-lists for home <-> edge iBGP & Cilium cluster
        ip prefix-list DN42-ALL seq 10 permit 172.20.0.0/14 le 29
        ip prefix-list DN42-ALL seq 20 permit 172.31.0.0/16 le 29
        ip prefix-list DN42-ALL seq 30 permit 10.100.0.0/14 le 29
        ip prefix-list DN42-ALL seq 40 permit 10.127.0.0/16 le 29
        !
        ip prefix-list HOME-CAFEINA-V4 seq 10 permit 172.20.195.162/32
        ip prefix-list HOME-CAFEINA-V4 seq 20 permit 172.20.195.176/28 le 32
        !
        ip prefix-list HOME-PRIVATE-V4 seq 10 permit 192.168.1.0/24
        ip prefix-list HOME-PRIVATE-V4 seq 20 permit 192.168.10.0/24 le 32
        ip prefix-list HOME-PRIVATE-V4 seq 30 permit 192.168.50.0/24
        ip prefix-list HOME-PRIVATE-V4 seq 40 permit 192.168.80.0/24
        ip prefix-list HOME-PRIVATE-V4 seq 50 permit 192.168.3.0/24
        !
        ip prefix-list CILIUM-LB-POOL seq 10 permit 192.168.10.200/29 le 32
        !
        ipv6 prefix-list DN42-ALL-V6 seq 10 permit fd00::/8 ge 44 le 64
        ipv6 prefix-list DN42-ALL-V6 seq 20 permit fd18:a623:e3a5::/48 le 128
        !
        ipv6 prefix-list HOME-CAFEINA-V6 seq 10 permit fd18:a623:e3a5::2/128
        ipv6 prefix-list HOME-CAFEINA-V6 seq 20 permit fd18:a623:e3a5:1::/64
        ipv6 prefix-list HOME-CAFEINA-V6 seq 30 permit fd18:a623:e3a5:10::/64
        !
        route-map EDGE-IBGP-IN-V4 permit 10
         match ip address prefix-list DN42-ALL
        exit
        route-map EDGE-IBGP-IN-V4 deny 99
        exit
        !
        route-map EDGE-IBGP-OUT-V4 permit 10
         match ip address prefix-list HOME-CAFEINA-V4
        exit
        route-map EDGE-IBGP-OUT-V4 permit 20
         match ip address prefix-list HOME-PRIVATE-V4
         set community no-export additive
        exit
        route-map EDGE-IBGP-OUT-V4 deny 99
        exit
        !
        route-map EDGE-IBGP-IN-V6 permit 10
         match ipv6 address prefix-list DN42-ALL-V6
        exit
        route-map EDGE-IBGP-IN-V6 deny 99
        exit
        !
        route-map EDGE-IBGP-OUT-V6 permit 10
         match ipv6 address prefix-list HOME-CAFEINA-V6
        exit
        route-map EDGE-IBGP-OUT-V6 deny 99
        exit
        !
        route-map CILIUM-IN permit 10
         match ip address prefix-list CILIUM-LB-POOL
        exit
        route-map CILIUM-IN deny 99
        exit
        !
        route-map CILIUM-OUT deny 10
        exit
      '';

      # Advertise inter-VRF-leaked home CAFEINA & RFC1918 prefixes into `vrf-dn42` iBGP
      # without requiring dummy blackhole routes in table 42 (preserves VPP ip4/6-lookup-in-table 0)
      extraBgpGlobalConfig = ''
        no bgp network import-check
      '';

      extraBgpIpv4Config = ''
        network 172.20.195.162/32
        network 172.20.195.176/28
        network 192.168.1.0/24
        network 192.168.10.0/24
        network 192.168.50.0/24
        network 192.168.80.0/24
        network 192.168.3.0/24
        maximum-paths 8
      '';

      extraBgpIpv6Config = ''
        network fd18:a623:e3a5::2/128
        network fd18:a623:e3a5:1::/64
        network fd18:a623:e3a5:10::/64
      '';

      # Clean default-VRF BGP instance exclusively for Talos / Cilium Kubernetes (AS64512 <-> AS65000)
      extraFrrPostConfig = lib.optionalString cfg.ciliumBgp.enable ''
        router bgp ${toString cfg.ciliumBgp.localAs}
         bgp router-id 192.168.10.1
         no bgp default ipv4-unicast
         bgp log-neighbor-changes
         bgp graceful-restart
         neighbor CILIUM peer-group
         neighbor CILIUM remote-as ${toString cfg.ciliumBgp.remoteAs}
         neighbor CILIUM bfd profile cafeina-ibgp
         ${ciliumNeighborsConfig}
         address-family ipv4 unicast
          maximum-paths 8
          neighbor CILIUM activate
          neighbor CILIUM route-map CILIUM-IN in
          neighbor CILIUM route-map CILIUM-OUT out
         exit-address-family
        exit
      '';
    };

    # Kea DHCPv4 inside `netns: dataplane` preserving exact ER-4 subnets, UniFi Option 43, and .50.41 static lease
    services.kea.dhcp4 = {
      enable = true;
      settings = {
        interfaces-config = {
          interfaces = [
            cfg.lanInterfaces.lan
            cfg.lanInterfaces.dmz
            cfg.lanInterfaces.mgmt
          ];
        };
        lease-database = {
          type = "memfile";
          persist = true;
          name = "/var/lib/kea/dhcp4.leases";
        };
        valid-lifetime = 86400;
        renew-timer = 43200;
        rebind-timer = 75600;
        option-def = [
          {
            name = "unifi-address";
            code = 1;
            space = "ubnt";
            type = "ipv4-address";
          }
          {
            name = "vendor-encapsulated-options";
            code = 43;
            space = "dhcp4";
            type = "empty";
            encapsulate = "ubnt";
          }
        ];
        subnet4 = [
          {
            id = 1;
            subnet = "192.168.1.0/24";
            interface = cfg.lanInterfaces.lan;
            pools = [ { pool = "192.168.1.11 - 192.168.1.240"; } ];
            option-data = [
              {
                name = "routers";
                data = "192.168.1.1";
              }
              {
                name = "domain-name-servers";
                data = "192.168.1.1";
              }
              {
                name = "vendor-encapsulated-options";
                space = "dhcp4";
              }
              {
                name = "unifi-address";
                space = "ubnt";
                data = "192.168.1.126";
              }
            ];
          }
          {
            id = 10;
            subnet = "192.168.10.0/24";
            interface = cfg.lanInterfaces.dmz;
            pools = [ { pool = "192.168.10.10 - 192.168.10.239"; } ];
            option-data = [
              {
                name = "routers";
                data = "192.168.10.1";
              }
              {
                name = "domain-name-servers";
                data = "192.168.10.1";
              }
            ];
          }
          {
            id = 50;
            subnet = "192.168.50.0/24";
            interface = cfg.lanInterfaces.mgmt;
            pools = [ { pool = "192.168.50.10 - 192.168.50.240"; } ];
            option-data = [
              {
                name = "routers";
                data = "192.168.50.1";
              }
              {
                name = "domain-name-servers";
                data = "192.168.50.1";
              }
            ];
            reservations = [
              {
                hw-address = "ac:1f:6b:e6:f4:9e";
                ip-address = "192.168.50.41";
                hostname = "server";
              }
            ];
          }
        ];
      };
    };

    systemd.services.kea-dhcp4-server = {
      requires = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      after = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      serviceConfig.NetworkNamespacePath = "/var/run/netns/${vppNetns}";
    };

    # IPv6 SLAAC Router Advertisements for native DN42 ULA subnets (`fd18:a623:e3a5::/48`)
    services.radvd = {
      enable = true;
      config = ''
        interface ${cfg.lanInterfaces.lan} {
          AdvSendAdvert on;
          AdvDefaultLifetime 0;
          prefix fd18:a623:e3a5:1::/64 {
            AdvOnLink on;
            AdvAutonomous on;
          };
          route fd00::/8 {
            AdvRouteLifetime 1800;
          };
          RDNSS fd18:a623:e3a5:1::1 {};
        };

        interface ${cfg.lanInterfaces.dmz} {
          AdvSendAdvert on;
          AdvDefaultLifetime 0;
          prefix fd18:a623:e3a5:10::/64 {
            AdvOnLink on;
            AdvAutonomous on;
          };
          route fd00::/8 {
            AdvRouteLifetime 1800;
          };
          RDNSS fd18:a623:e3a5:10::1 {};
        };
      '';
    };

    systemd.services.radvd = {
      requires = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      after = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      serviceConfig.NetworkNamespacePath = "/var/run/netns/${vppNetns}";
    };

    # Unbound DNSSEC recursive resolver + split-horizon `.dn42` Anycast forwarding via iBGP
    services.unbound = {
      enable = true;
      settings = {
        server = {
          interface = [
            "127.0.0.1"
            "192.168.1.1"
            "192.168.10.1"
            "192.168.50.1"
            "fd18:a623:e3a5:1::1"
            "fd18:a623:e3a5:10::1"
          ];
          access-control = [
            "127.0.0.0/8 allow"
            "192.168.1.0/24 allow"
            "192.168.10.0/24 allow"
            "192.168.50.0/24 allow"
            "192.168.80.0/24 allow"
            "192.168.3.0/24 allow"
            "fd18:a623:e3a5::/48 allow"
          ];
          qname-minimisation = true;
          aggressive-nsec = true;
          so-reuseport = true;
          harden-glue = true;
          harden-dnssec-stripped = true;
          prefetch = true;
          domain-insecure = [
            "dn42"
            "20.172.in-addr.arpa"
            "21.172.in-addr.arpa"
            "22.172.in-addr.arpa"
            "23.172.in-addr.arpa"
            "d.f.ip6.arpa"
          ];
          private-domain = [ "dn42" ];
          local-zone = [
            "\"20.172.in-addr.arpa.\" nodefault"
            "\"21.172.in-addr.arpa.\" nodefault"
            "\"22.172.in-addr.arpa.\" nodefault"
            "\"23.172.in-addr.arpa.\" nodefault"
            "\"d.f.ip6.arpa.\" nodefault"
          ];
        };
        forward-zone = [
          {
            name = "dn42.";
            forward-addr = [
              "fd42:d42:d42:54::1"
              "172.20.0.53"
            ];
          }
          {
            name = "20.172.in-addr.arpa.";
            forward-addr = [ "172.20.0.53" ];
          }
          {
            name = "21.172.in-addr.arpa.";
            forward-addr = [ "172.20.0.53" ];
          }
          {
            name = "22.172.in-addr.arpa.";
            forward-addr = [ "172.20.0.53" ];
          }
          {
            name = "23.172.in-addr.arpa.";
            forward-addr = [ "172.20.0.53" ];
          }
          {
            name = "d.f.ip6.arpa.";
            forward-addr = [ "fd42:d42:d42:54::1" ];
          }
          {
            name = ".";
            forward-tls-upstream = true;
            forward-addr = [
              "1.1.1.1@853#cloudflare-dns.com"
              "1.0.0.1@853#cloudflare-dns.com"
            ];
          }
        ];
      };
    };

    systemd.services.unbound = {
      requires = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      after = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      serviceConfig.NetworkNamespacePath = "/var/run/netns/${vppNetns}";
    };

    # Cloudflare Dynamic DNS (`home.cafeina.me`) via scoped sops-nix API token
    services.cloudflare-dyndns = lib.mkIf (cfg.ddns.enable && cfg.ddns.apiTokenFile != null) {
      enable = true;
      domains = cfg.ddns.domains;
      ipv4 = true;
      ipv6 = cfg.wan.ipv6Enable;
      apiTokenFile = cfg.ddns.apiTokenFile;
    };

    # Prometheus node exporter on :9100 inside dataplane netns (matching ER-4 FW-MGMT rule 30)
    services.prometheus.exporters.node = {
      enable = true;
      port = 9100;
      listenAddress = "192.168.50.1";
    };

    systemd.services.prometheus-node-exporter = {
      requires = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      after = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      serviceConfig.NetworkNamespacePath = "/var/run/netns/${vppNetns}";
    };
  };
}
