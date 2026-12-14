# Shared Inter-Router Backbone Module:
#   - Tailscale direct P2P (:41641/udp, `--accept-routes=false`, UDP GRO forwarding)
#   - 4-byte point-to-point GRE tunnel (`gre-ibgp0`) over Tailscale so dynamic FRR
#     routes never hit Tailscale TUN cryptokey-routing drops or table-52 conflicts
#   - FRRouting (`services.frr`) running inside VPP's `netns: dataplane`, speaking
#     RFC 8950 Extended Next-Hop MP-iBGP (`AS4242421902`) + 300ms BFD + next-hop-self
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.cafeinaBackbone;
  vppNetns = config.services.vppRouter.netns;

  greSetupScript = pkgs.writeShellScript "gre-ibgp0-setup" ''
    set -euo pipefail

    # Wait briefly for tailscale0 to acquire our 100.x.y.z address
    LOCAL_TS=""
    for _ in $(seq 1 5); do
      LOCAL_TS="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | head -n1 || true)"
      if [ -n "$LOCAL_TS" ]; then
        break
      fi
      sleep 2
    done

    if [ -z "$LOCAL_TS" ]; then
      echo "WARNING: tailscale0 has no IPv4 address yet; skipping gre-ibgp0 until Tailscale is authenticated" >&2
      exit 0
    fi

    PEER_TS="${cfg.peerTailscaleIp}"
    if [ -z "$PEER_TS" ] && [ -n "${cfg.peerTailscaleHostname}" ]; then
      for _ in $(seq 1 30); do
        PEER_TS="$(${pkgs.tailscale}/bin/tailscale ip -4 "${cfg.peerTailscaleHostname}" 2>/dev/null | head -n1 || true)"
        if [ -n "$PEER_TS" ]; then
          break
        fi
        sleep 2
      done
    fi

    if [ -z "$PEER_TS" ]; then
      echo "WARNING: peer Tailscale IP not resolved yet; skipping gre-ibgp0 until peer joins Tailscale" >&2
      exit 0
    fi

    ${pkgs.iproute2}/bin/ip link del gre-ibgp0 2>/dev/null || true
    ${pkgs.iproute2}/bin/ip tunnel add gre-ibgp0 mode gre local "$LOCAL_TS" remote "$PEER_TS" dev tailscale0 ttl 64
    ${lib.optionalString (cfg.vrf != null && cfg.vrfTableId != null) ''
      if ! ${pkgs.iproute2}/bin/ip link show dev ${cfg.vrf} >/dev/null 2>&1; then
        ${pkgs.iproute2}/bin/ip link add ${cfg.vrf} type vrf table ${toString cfg.vrfTableId}
      fi
      ${pkgs.iproute2}/bin/ip link set dev ${cfg.vrf} up
      ${pkgs.iproute2}/bin/ip link set dev gre-ibgp0 master ${cfg.vrf}
    ''}
    ${pkgs.iproute2}/bin/ip link set dev gre-ibgp0 mtu ${toString cfg.greMtu} up
    ${pkgs.iproute2}/bin/ip addr replace ${cfg.greLocalIpv4} dev gre-ibgp0
    ${pkgs.iproute2}/bin/ip -6 addr replace ${cfg.greLocalIpv6} dev gre-ibgp0

    # Static host-side transit routes connecting gre-ibgp0 <-> VPP DN42 tap
    ${lib.concatMapStringsSep "\n" (
      p:
      "${pkgs.iproute2}/bin/ip route replace ${p} via ${cfg.grePeerIpv4} dev gre-ibgp0${
        lib.optionalString (cfg.vrfTableId != null) " table ${toString cfg.vrfTableId}"
      }"
    ) cfg.greForwardIpv4}
    ${lib.concatMapStringsSep "\n" (
      p:
      "${pkgs.iproute2}/bin/ip -6 route replace ${p} via ${cfg.grePeerIpv6} dev gre-ibgp0${
        lib.optionalString (cfg.vrfTableId != null) " table ${toString cfg.vrfTableId}"
      }"
    ) cfg.greForwardIpv6}
  '';

  # Shared FRR iBGP configuration block merged with role-specific FRR config
  ibgpFrrConfig = ''
    frr defaults traditional
    log syslog informational
    !
    bfd
     profile cafeina-ibgp
      detect-multiplier 3
      receive-interval 300
      transmit-interval 300
     exit
    exit
    !
    ${cfg.extraFrrPreConfig}
    !
    router bgp ${toString cfg.asn}${lib.optionalString (cfg.vrf != null) " vrf ${cfg.vrf}"}
     bgp router-id ${cfg.routerId}
     no bgp default ipv4-unicast
     bgp log-neighbor-changes
     bgp graceful-restart
     !
     neighbor IBGP-PEERS peer-group
     neighbor IBGP-PEERS remote-as ${toString cfg.asn}
     neighbor IBGP-PEERS update-source ${cfg.ibgpUpdateSource}
     neighbor IBGP-PEERS capability extended-nexthop
     neighbor IBGP-PEERS bfd profile cafeina-ibgp
     neighbor IBGP-PEERS timers 10 30
     neighbor ${cfg.peerLoopbackIpv6} peer-group IBGP-PEERS
     neighbor ${cfg.peerLoopbackIpv6} description ${cfg.peerDescription}
     !
     ${cfg.extraBgpGlobalConfig}
     !
     address-family ipv4 unicast
      neighbor IBGP-PEERS activate
      neighbor IBGP-PEERS next-hop-self force
      neighbor IBGP-PEERS send-community both
      ${lib.optionalString (
        cfg.ibgpInRouteMapV4 != null
      ) "neighbor IBGP-PEERS route-map ${cfg.ibgpInRouteMapV4} in"}
      ${lib.optionalString (
        cfg.ibgpOutRouteMapV4 != null
      ) "neighbor IBGP-PEERS route-map ${cfg.ibgpOutRouteMapV4} out"}
      ${cfg.extraBgpIpv4Config}
     exit-address-family
     !
     address-family ipv6 unicast
      neighbor IBGP-PEERS activate
      neighbor IBGP-PEERS next-hop-self force
      neighbor IBGP-PEERS send-community both
      ${lib.optionalString (
        cfg.ibgpInRouteMapV6 != null
      ) "neighbor IBGP-PEERS route-map ${cfg.ibgpInRouteMapV6} in"}
      ${lib.optionalString (
        cfg.ibgpOutRouteMapV6 != null
      ) "neighbor IBGP-PEERS route-map ${cfg.ibgpOutRouteMapV6} out"}
      ${cfg.extraBgpIpv6Config}
     exit-address-family
    exit
    !
    ${cfg.extraFrrPostConfig}
    !
    line vty
    !
  '';
in
{
  options.services.cafeinaBackbone = {
    enable = lib.mkEnableOption "AS4242421902 Tailscale + GRE + FRR iBGP backbone";

    asn = lib.mkOption {
      type = lib.types.int;
      default = 4242421902;
    };

    vrf = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional Linux/FRR VRF name isolating DN42 iBGP & GRE transit (e.g. vrf-dn42).";
    };

    vrfTableId = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      description = "Numeric routing table ID backing `vrf` (e.g. 42).";
    };

    routerId = lib.mkOption {
      type = lib.types.str;
      description = "BGP Router ID (e.g. 172.20.195.161 on edge, 172.20.195.162 on fw0).";
    };

    ibgpUpdateSource = lib.mkOption {
      type = lib.types.str;
      default = "loop0";
    };

    peerLoopbackIpv6 = lib.mkOption {
      type = lib.types.str;
      description = "Remote router's CAFEINA loopback IPv6 for MP-iBGP (e.g. fd18:a623:e3a5::1 or ::2).";
    };

    peerDescription = lib.mkOption {
      type = lib.types.str;
      default = "cafeina-ibgp-peer";
    };

    peerTailscaleIp = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Static Tailscale 100.x.y.z IP of the peer router (takes precedence over peerTailscaleHostname).";
    };

    peerTailscaleHostname = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Tailscale MagicDNS hostname of the peer router (e.g. edge or fw0).";
    };

    tailscaleAdvertiseRoutes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Optional Tailscale subnet routes advertised for mobile admin devices.";
    };

    tailscaleAdvertiseExitNode = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Advertise this router as a Tailscale Exit Node (`--advertise-exit-node`).";
    };

    tailscaleAuthKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    udpGroInterface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Physical/virtual interface in default netns on which to enable rx-udp-gro-forwarding.";
    };

    greMtu = lib.mkOption {
      type = lib.types.int;
      default = 1396;
    };

    greLocalIpv4 = lib.mkOption { type = lib.types.str; };
    grePeerIpv4 = lib.mkOption { type = lib.types.str; };
    greLocalIpv6 = lib.mkOption { type = lib.types.str; };
    grePeerIpv6 = lib.mkOption { type = lib.types.str; };

    greForwardIpv4 = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };

    greForwardIpv6 = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };

    enableRpki = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Load FRR bgpd -M rpki module (enabled on edge for DN42 StayRTR validation).";
    };

    ibgpInRouteMapV4 = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    ibgpOutRouteMapV4 = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    ibgpInRouteMapV6 = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    ibgpOutRouteMapV6 = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    extraFrrPreConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };

    extraBgpGlobalConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };

    extraBgpIpv4Config = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };

    extraBgpIpv6Config = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };

    extraFrrPostConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.kernelModules = [
      "ip_gre"
      "vrf"
    ];

    # Tailscale runs in default netns with --accept-routes=false so table 52 never fights FRR.
    services.tailscale = {
      enable = true;
      openFirewall = false;
      useRoutingFeatures = "both";
      authKeyFile = lib.mkIf (cfg.tailscaleAuthKeyFile != null) cfg.tailscaleAuthKeyFile;
      extraUpFlags = [
        "--accept-routes=false"
      ]
      ++ lib.optional (!cfg.tailscaleAdvertiseExitNode) "--snat-subnet-routes=false"
      ++ lib.optional cfg.tailscaleAdvertiseExitNode "--advertise-exit-node"
      ++ lib.optional (cfg.tailscaleAdvertiseRoutes != [ ]) (
        "--advertise-routes=" + lib.concatStringsSep "," cfg.tailscaleAdvertiseRoutes
      );
    };

    # Enable Linux UDP GRO forwarding for high-speed Tailscale/WireGuard throughput
    systemd.services.tailscale-udp-gro = lib.mkIf (cfg.udpGroInterface != null) {
      description = "Enable UDP GRO forwarding on ${cfg.udpGroInterface}";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "enable-udp-gro" ''
          ${pkgs.ethtool}/bin/ethtool -K ${cfg.udpGroInterface} rx-udp-gro-forwarding on rx-gro-list off || true
        '';
      };
    };

    systemd.services.gre-ibgp0 = {
      description = "Point-to-point GRE over Tailscale carrier for FRR iBGP";
      after = [
        "tailscaled.service"
        "vpp.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${greSetupScript}";
        ExecStop = "-${pkgs.iproute2}/bin/ip link del gre-ibgp0";
      };
    };

    # FRRouting runs directly inside VPP's `netns: dataplane` so Zebra Netlink routes sync into VPP FIB
    services.frr = {
      bgpd = {
        enable = true;
        extraOptions = lib.optionals cfg.enableRpki [
          "-M"
          "rpki"
        ];
      };
      bfdd.enable = true;
      config = ibgpFrrConfig;
    };

    systemd.services.frr = {
      requires = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      after = [
        "netns-dataplane.service"
        "vpp.service"
        "gre-ibgp0.service"
      ];
      serviceConfig = {
        NetworkNamespacePath = "/var/run/netns/${vppNetns}";
      };
    };

    # Keep default-netns host forwarding & MSS clamping clean on gre-ibgp0
    networking.nftables = {
      enable = true;
      tables.cafeina-host = {
        family = "inet";
        content = ''
          chain forward {
            type filter hook forward priority filter; policy accept;
            iifname "gre-ibgp0" tcp flags syn tcp option maxseg size set rt mtu
            oifname "gre-ibgp0" tcp flags syn tcp option maxseg size set rt mtu
            iifname "tailscale0" tcp flags syn tcp option maxseg size set rt mtu
            oifname "tailscale0" tcp flags syn tcp option maxseg size set rt mtu
          }
        '';
      };
    };
  };
}
