# DN42 Border Router Services for Ginernet `edge` (`AS4242421902` — `CAFEINA`).
# Runs on top of the exact same VPP 26.10 + linux-cp (`netns: dataplane`) + FRR stack as `fw0`:
#   - Terminates all DN42 WireGuard peers natively in VPP (`wireguard_plugin.so` + `lcp ... tun`)
#   - Validates DN42 ROAs via offline-resilient `pkgs.stayrtr` + FRR `bgpd -M rpki`
#   - Speaks RFC 8950 Extended Next-Hop MP-eBGP to DN42 peers and MP-iBGP to `fw0`
#   - Enforces strict aggregate-only export (`172.20.195.160/27`, `fd18:a623:e3a5::/48`) and
#     `no-export` / RFC1918 leak guards
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.dn42Edge;
  vppNetns = config.services.vppRouter.netns;

  # Convert declarative `dn42Edge.peers` into VPP native WireGuard TUN interfaces
  dn42WgTunnels = lib.mapAttrs (name: peer: {
    listenPort = peer.listenPort;
    privateKeyFile = cfg.wireguardPrivateKeyFile;
    srcAddress =
      if peer.outerSrcAddress != null then
        peer.outerSrcAddress
      else if peer.endpointIsIpv6 then
        cfg.wanIpv6Address
      else
        cfg.wanIpv4Address;
    hostIf = "dn42-${name}";
    vrf = cfg.vrf;
    lcpTun = true;
    mtu = peer.mtu;
    ip4Mss = 1380;
    ip6Mss = 1360;
    unnumberedFrom = "loop0";
    addresses = peer.localTunnelAddresses;
    linuxLinkLocal = "${cfg.localLinkLocal}/64";
    peerLinkLocal = if peer.peerBgpAddress != null then peer.peerBgpAddress else peer.peerLinkLocal;
    peers = [
      {
        description = "dn42-${name} (AS${toString peer.asn})";
        publicKey = peer.publicKey;
        presharedKeyFile = peer.presharedKeyFile;
        endpoint = peer.endpointAddress;
        dstPort = peer.endpointPort;
        allowedIps = [
          "172.20.0.0/14"
          "172.31.0.0/16"
          "10.100.0.0/14"
          "10.127.0.0/16"
          "fd00::/8"
          "fe80::/64"
        ];
        persistentKeepalive = 25;
      }
    ];
  }) cfg.peers;

  # Helper: FRR neighbor identifier supporting link-local, explicit ULA/IPv4, or RFC 5549 interface peering
  peerNeighborId =
    name: peer:
    if peer.useInterfacePeering then
      "dn42-${name}"
    else if peer.peerBgpAddress != null then
      peer.peerBgpAddress
    else
      peer.peerLinkLocal;

  # Helper: per-peer DN42 BGP community-lists & inbound route-maps (worst-hop latency/bandwidth/crypto)
  mkPeerCommunityPolicy =
    name: peer:
    let
      tag = lib.toUpper (lib.replaceStrings [ "-" "." ] [ "_" "_" ] name);
      betterLat = lib.range 1 (peer.latency - 1);
      higherBw = lib.range (peer.bandwidth + 1) 29;
      higherCrypto = lib.range (peer.crypto + 1) 34;
      worseCrypto = lib.range 31 (peer.crypto - 1);

      stripCommList =
        let
          items =
            map (n: "64511:${toString n}") betterLat
            ++ map (n: "64511:${toString n}") higherBw
            ++ map (n: "64511:${toString n}") higherCrypto;
        in
        lib.optionalString (items != [ ]) (
          lib.concatMapStringsSep "\n" (c: "bgp community-list standard DN42-STRIP-${tag} permit ${c}") items
        );

      worseCryptoList = lib.optionalString (worseCrypto != [ ]) (
        lib.concatMapStringsSep "\n" (
          n: "bgp community-list standard DN42-WORSE-CRYPTO-${tag} permit 64511:${toString n}"
        ) worseCrypto
      );

      effLocalPref = if cfg.drainMode then 10 else peer.localPref;

      mkInboundMap = af: pfxMatch: ''
        route-map DN42-IN-${tag}-${af} deny 10
         match rpki invalid
        exit
        ${lib.optionalString cfg.rejectRpkiUnknown ''
          route-map DN42-IN-${tag}-${af} deny 12
           match rpki notfound
          exit
        ''}
        route-map DN42-IN-${tag}-${af} deny 15
         match as-path DN42-BOGON-AS
        exit
        route-map DN42-IN-${tag}-${af} deny 18
         match as-path DN42-TOO-LONG
        exit
        route-map DN42-IN-${tag}-${af} deny 20
         ${pfxMatch} CAFEINA-OWN-${af}
        exit
        route-map DN42-IN-${tag}-${af} permit 30
         ${pfxMatch} DN42-VALID-${af}
         set local-preference ${toString effLocalPref}
         ${lib.optionalString (stripCommList != "") "set comm-list DN42-STRIP-${tag} delete"}
         set community 64511:${toString peer.latency} 64511:${toString peer.bandwidth} additive
         ${lib.optionalString (worseCrypto != [ ]) "on-match goto 40"}
        exit
        route-map DN42-IN-${tag}-${af} deny 35
        exit
        ${lib.optionalString (worseCrypto != [ ]) ''
          route-map DN42-IN-${tag}-${af} permit 40
           match community DN42-WORSE-CRYPTO-${tag}
          exit
          route-map DN42-IN-${tag}-${af} permit 50
           set community 64511:${toString peer.crypto} additive
          exit
        ''}
        route-map DN42-IN-${tag}-${af} deny 99
        exit
      '';
    in
    ''
      ! Per-peer DN42 transit & community policy for `${name}` (lat=${toString peer.latency}, bw=${toString peer.bandwidth}, crypto=${toString peer.crypto})
      ${stripCommList}
      ${worseCryptoList}
      ${mkInboundMap "V4" "match ip address prefix-list"}
      ${mkInboundMap "V6" "match ipv6 address prefix-list"}
    '';

  dn42PeerPolicies = lib.concatStringsSep "\n!\n" (
    lib.mapAttrsToList mkPeerCommunityPolicy cfg.peers
  );

  # Generate FRR eBGP neighbor stanzas for each DN42 peer (link-local, ULA/IPv4, or RFC 5549 interface)
  dn42FrrNeighborsGlobal = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: peer:
      let
        nbr = peerNeighborId name peer;
      in
      if peer.useInterfacePeering then
        ''
          neighbor ${nbr} interface peer-group DN42-EBGP
          neighbor ${nbr} interface remote-as ${toString peer.asn}
          neighbor ${nbr} description dn42-${name}-AS${toString peer.asn}
        ''
      else if peer.peerBgpAddress != null then
        ''
          neighbor ${nbr} peer-group DN42-EBGP
          neighbor ${nbr} remote-as ${toString peer.asn}
          neighbor ${nbr} description dn42-${name}-AS${toString peer.asn}
        ''
      else
        ''
          neighbor ${nbr} peer-group DN42-EBGP
          neighbor ${nbr} remote-as ${toString peer.asn}
          neighbor ${nbr} interface dn42-${name}
          neighbor ${nbr} update-source ${cfg.localLinkLocal}
          neighbor ${nbr} description dn42-${name}-AS${toString peer.asn}
        ''
    ) cfg.peers
  );

  dn42FrrNeighborsV4 = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: peer:
      let
        nbr = peerNeighborId name peer;
        tag = lib.toUpper (lib.replaceStrings [ "-" "." ] [ "_" "_" ] name);
      in
      ''
        neighbor ${nbr} activate
        neighbor ${nbr} route-map DN42-IN-${tag}-V4 in
      ''
    ) cfg.peers
  );

  dn42FrrNeighborsV6 = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: peer:
      let
        nbr = peerNeighborId name peer;
        tag = lib.toUpper (lib.replaceStrings [ "-" "." ] [ "_" "_" ] name);
      in
      ''
        neighbor ${nbr} activate
        neighbor ${nbr} route-map DN42-IN-${tag}-V6 in
      ''
    ) cfg.peers
  );

  stayrtrFetchScript = pkgs.writeShellScript "stayrtr-dn42-fetch" ''
    set -euo pipefail
    CACHE_DIR="/var/lib/stayrtr"
    TMP_FILE="$CACHE_DIR/dn42_roa_46.json.tmp"
    TARGET="$CACHE_DIR/dn42_roa_46.json"

    mkdir -p "$CACHE_DIR"
    if ${pkgs.curl}/bin/curl -fsSL --max-time 30 "${cfg.roaJsonUrl}" -o "$TMP_FILE"; then
      # Verify valid JSON before atomic swap
      if ${pkgs.jq}/bin/jq -e '.roas | length > 0' "$TMP_FILE" >/dev/null 2>&1; then
        mv -f "$TMP_FILE" "$TARGET"
        echo "Updated DN42 ROA cache ($TARGET)"
      else
        rm -f "$TMP_FILE"
        echo "WARNING: fetched ROA JSON failed validation; keeping existing cache" >&2
      fi
    else
      rm -f "$TMP_FILE"
      echo "WARNING: failed to fetch ${cfg.roaJsonUrl}; keeping existing cache" >&2
    fi
  '';
in
{
  options.services.dn42Edge = {
    enable = lib.mkEnableOption "DN42 AS4242421902 (CAFEINA) VPP eBGP border router services";

    asn = lib.mkOption {
      type = lib.types.int;
      default = 4242421902;
    };

    vrf = lib.mkOption {
      type = lib.types.str;
      default = "vrf-dn42";
      description = "Dedicated VPP/Linux/FRR VRF isolating all DN42 WireGuard tunnels, loopback, BGP, and RPKI.";
    };

    vrfTableId = lib.mkOption {
      type = lib.types.int;
      default = 42;
      description = "Numeric VPP FIB and Linux routing table ID backing `vrf`.";
    };

    rpkiBindAddress = lib.mkOption {
      type = lib.types.str;
      default = "169.254.42.1";
      description = "VRF-local link-local IP assigned to `vrf` for per-VRF StayRTR <-> FRR RPKI-to-Router TCP.";
    };

    ownIpv4Prefix = lib.mkOption {
      type = lib.types.str;
      default = "172.20.195.160/27";
    };

    ownIpv6Prefix = lib.mkOption {
      type = lib.types.str;
      default = "fd18:a623:e3a5::/48";
    };

    localLinkLocal = lib.mkOption {
      type = lib.types.str;
      default = "fe80::1902";
      description = "Deterministic link-local IPv6 address configured on every DN42 WireGuard TUN interface.";
    };

    wanIpv4Address = lib.mkOption {
      type = lib.types.str;
      description = "Primary Ginernet public IPv4 address used as default outer WireGuard source.";
    };

    wanIpv6Address = lib.mkOption {
      type = lib.types.str;
      description = "Primary Ginernet public IPv6 address (in 2a03:c7c0:0345::/64) used as IPv6 outer WireGuard source.";
    };

    wireguardPrivateKeyFile = lib.mkOption {
      type = lib.types.str;
      description = "Runtime sops-nix secret path containing the AS4242421902 DN42 WireGuard private key.";
    };

    roaJsonUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://dn42.burble.com/roa/dn42_roa_46.json";
    };

    stayrtrPort = lib.mkOption {
      type = lib.types.int;
      default = 8282;
    };

    drainMode = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "IPng-style graceful maintenance drain: stops exporting CAFEINA prefixes and lowers local-pref on DN42 eBGP peers.";
    };

    originRegion = lib.mkOption {
      type = lib.types.int;
      default = 41;
      description = "DN42 region community (64511:<region>) tagged on originated prefixes (41 = Europe).";
    };

    originBandwidth = lib.mkOption {
      type = lib.types.int;
      default = 26;
      description = "DN42 bandwidth community (64511:<bw>) tagged on originated prefixes (26 = >=1 Gbps).";
    };

    originCrypto = lib.mkOption {
      type = lib.types.int;
      default = 34;
      description = "DN42 crypto community (64511:<crypto>) tagged on originated prefixes (34 = WireGuard PFS).";
    };

    rejectRpkiUnknown = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Drop RPKI notfound/unknown routes in addition to RPKI invalid routes.";
    };

    maxAsPathLength = lib.mkOption {
      type = lib.types.int;
      default = 32;
      description = "Maximum accepted AS_PATH hop count on DN42 eBGP sessions.";
    };

    peers = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            asn = lib.mkOption { type = lib.types.int; };
            publicKey = lib.mkOption { type = lib.types.str; };
            presharedKeyFile = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            endpointAddress = lib.mkOption { type = lib.types.str; };
            endpointPort = lib.mkOption { type = lib.types.int; };
            endpointIsIpv6 = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            outerSrcAddress = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            listenPort = lib.mkOption { type = lib.types.int; };
            peerLinkLocal = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Peer link-local IPv6 address (e.g. fe80::207). Omit if using peerBgpAddress or useInterfacePeering.";
            };
            peerBgpAddress = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Explicit peer DN42 ULA/IPv4 BGP address (avoids link-local collisions when multiple peers use fe80::1).";
            };
            useInterfacePeering = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Use FRR RFC 5549 interface-based peering (`neighbor dn42-<name> interface`), immune to fe80:: collisions.";
            };
            latency = lib.mkOption {
              type = lib.types.ints.between 1 9;
              default = 4;
              description = "DN42 latency community (64511:1 <=2.7ms, 2 <=7.3ms, 3 <=20ms, 4 <=55ms, 5 <=148ms, ..., 9 >2981ms).";
            };
            bandwidth = lib.mkOption {
              type = lib.types.ints.between 21 29;
              default = 26;
              description = "DN42 bandwidth community (64511:25 >=100Mbps, 26 >=1Gbps, 27 >=10Gbps).";
            };
            crypto = lib.mkOption {
              type = lib.types.ints.between 31 34;
              default = 34;
              description = "DN42 crypto community (64511:31 unencrypted .. 34 encrypted+PFS WireGuard).";
            };
            localPref = lib.mkOption {
              type = lib.types.int;
              default = 100;
              description = "BGP local-preference assigned to routes received from this peer (overridden to 10 in drainMode).";
            };
            localTunnelAddresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            mtu = lib.mkOption {
              type = lib.types.int;
              default = 1420;
            };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    # Disable Avahi on public cloud edge router
    services.avahi.enable = lib.mkForce false;

    # Register dedicated DN42 VRF (VPP table + Linux VRF in dataplane & host netns)
    services.vppRouter.vrfs.${cfg.vrf} = {
      tableId = cfg.vrfTableId;
      createInHostNetns = true;
      loopbackAddresses = [ "${cfg.rpkiBindAddress}/32" ];
    };

    # Register all DN42 peers natively in VPP WireGuard (`wireguard_plugin.so` + `lcp ... tun`)
    services.vppRouter.wireguardTunnels = dn42WgTunnels;

    # Offline-resilient StayRTR RPKI-to-Router validator for DN42 ROAs
    systemd.tmpfiles.rules = [
      "d /var/lib/stayrtr 0755 root root -"
    ];

    systemd.services.stayrtr-dn42-fetch = {
      description = "Refresh DN42 ROA JSON cache for StayRTR";
      after = [ "vpp.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${stayrtrFetchScript}";
      };
    };

    systemd.timers.stayrtr-dn42-fetch = {
      description = "Periodic DN42 ROA JSON refresh timer";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "15min";
        Unit = "stayrtr-dn42-fetch.service";
      };
    };

    systemd.services.stayrtr-dn42 = {
      description = "StayRTR DN42 RPKI-to-Router server (netns: ${vppNetns}, vrf: ${cfg.vrf})";
      requires = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      after = [
        "netns-dataplane.service"
        "vpp.service"
      ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        NetworkNamespacePath = "/var/run/netns/${vppNetns}";
        ExecStartPre = pkgs.writeShellScript "stayrtr-bootstrap-file" ''
          mkdir -p /var/lib/stayrtr
          if [ ! -f /var/lib/stayrtr/dn42_roa_46.json ]; then
            echo '{"metadata":{"counts":0,"generated":0,"valid":0},"roas":[]}' > /var/lib/stayrtr/dn42_roa_46.json
          fi
        '';
        ExecStart = "${pkgs.iproute2}/bin/ip vrf exec ${cfg.vrf} ${pkgs.stayrtr}/bin/stayrtr -bind=${cfg.rpkiBindAddress}:${toString cfg.stayrtrPort} -cache=/var/lib/stayrtr/dn42_roa_46.json -checktime=false -refresh=300";
        Restart = "always";
        RestartSec = "5s";
      };
    };

    # FRR `-M rpki` + DN42 eBGP policy integrated with the shared AS4242421902 iBGP backbone in `vrf-dn42`
    services.cafeinaBackbone = {
      vrf = cfg.vrf;
      vrfTableId = cfg.vrfTableId;
      enableRpki = true;
      ibgpInRouteMapV4 = "HOME-IBGP-IN-V4";
      ibgpOutRouteMapV4 = "HOME-IBGP-OUT-V4";
      ibgpInRouteMapV6 = "HOME-IBGP-IN-V6";
      ibgpOutRouteMapV6 = "HOME-IBGP-OUT-V6";

      extraFrrPreConfig = ''
        !
        ! Per-VRF aggregate pull-up blackhole routes & StayRTR RPKI cache inside `${cfg.vrf}`
        vrf ${cfg.vrf}
         ip route ${cfg.ownIpv4Prefix} blackhole 254
         ipv6 route ${cfg.ownIpv6Prefix} blackhole 254
         rpki
          rpki polling_period 300
          rpki expire_interval 3600
          rpki cache tcp ${cfg.rpkiBindAddress} ${toString cfg.stayrtrPort} preference 1
         exit
        exit-vrf
        !
        ! Strict DN42 IPv4 & IPv6 prefix-lists
        ip prefix-list DN42-VALID-V4 seq 10 permit 172.20.0.0/14 ge 21 le 29
        ip prefix-list DN42-VALID-V4 seq 15 permit 172.20.0.0/24 ge 28 le 32
        ip prefix-list DN42-VALID-V4 seq 20 permit 172.21.0.0/24 ge 28 le 32
        ip prefix-list DN42-VALID-V4 seq 25 permit 172.22.0.0/24 ge 28 le 32
        ip prefix-list DN42-VALID-V4 seq 30 permit 172.23.0.0/24 ge 28 le 32
        ip prefix-list DN42-VALID-V4 seq 35 permit 172.31.0.0/16 ge 21 le 29
        ip prefix-list DN42-VALID-V4 seq 40 permit 10.100.0.0/14 ge 21 le 29
        ip prefix-list DN42-VALID-V4 seq 45 permit 10.127.0.0/16 ge 21 le 29
        !
        ip prefix-list CAFEINA-OWN-V4 seq 10 permit ${cfg.ownIpv4Prefix}
        !
        ipv6 prefix-list DN42-VALID-V6 seq 10 permit fd00::/8 ge 44 le 64
        ipv6 prefix-list CAFEINA-OWN-V6 seq 10 permit ${cfg.ownIpv6Prefix}
        !
        ! Bogon ASN & excessive AS_PATH guards (transit hygiene: never accept or re-export bogon/loop paths)
        bgp as-path access-list DN42-BOGON-AS permit _(0|23456|6449[6-9]|6450[0-9]|6451[0-1]|65535|6553[6-9]|6554[0-9]|6555[0-1]|4294967295)_
        bgp as-path access-list DN42-TOO-LONG permit ^([0-9]+ ){${toString cfg.maxAsPathLength},}[0-9]+$
        !
        ! Tag locally originated CAFEINA prefixes with DN42 region/crypto/bandwidth/latency communities
        route-map CAFEINA-ORIGIN permit 10
         set community 64511:1 64511:${toString cfg.originBandwidth} 64511:${toString cfg.originCrypto} 64511:${toString cfg.originRegion} additive
        exit
        !
        ! Default DN42 eBGP inbound route-maps (overridden per peer with link-specific 64511:* communities)
        route-map DN42-EBGP-IN-V4 deny 10
         match rpki invalid
        exit
        ${lib.optionalString cfg.rejectRpkiUnknown ''
          route-map DN42-EBGP-IN-V4 deny 12
           match rpki notfound
          exit
        ''}
        route-map DN42-EBGP-IN-V4 deny 15
         match as-path DN42-BOGON-AS
        exit
        route-map DN42-EBGP-IN-V4 deny 18
         match as-path DN42-TOO-LONG
        exit
        route-map DN42-EBGP-IN-V4 deny 20
         match ip address prefix-list CAFEINA-OWN-V4
        exit
        route-map DN42-EBGP-IN-V4 permit 30
         match ip address prefix-list DN42-VALID-V4
         ${lib.optionalString cfg.drainMode "set local-preference 10"}
        exit
        route-map DN42-EBGP-IN-V4 deny 99
        exit
        !
        route-map DN42-EBGP-IN-V6 deny 10
         match rpki invalid
        exit
        ${lib.optionalString cfg.rejectRpkiUnknown ''
          route-map DN42-EBGP-IN-V6 deny 12
           match rpki notfound
          exit
        ''}
        route-map DN42-EBGP-IN-V6 deny 15
         match as-path DN42-BOGON-AS
        exit
        route-map DN42-EBGP-IN-V6 deny 18
         match as-path DN42-TOO-LONG
        exit
        route-map DN42-EBGP-IN-V6 deny 20
         match ipv6 address prefix-list CAFEINA-OWN-V6
        exit
        route-map DN42-EBGP-IN-V6 permit 30
         match ipv6 address prefix-list DN42-VALID-V6
         ${lib.optionalString cfg.drainMode "set local-preference 10"}
        exit
        route-map DN42-EBGP-IN-V6 deny 99
        exit
        !
        ${dn42PeerPolicies}
        !
        ! DN42 eBGP outbound route-maps (full DN42 transit; NEVER leak RFC1918, no-export, bogon ASNs, or RPKI invalid)
        ${
          if cfg.drainMode then
            ''
              route-map DN42-EBGP-OUT-V4 deny 10
              exit
              route-map DN42-EBGP-OUT-V6 deny 10
              exit
            ''
          else
            ''
              route-map DN42-EBGP-OUT-V4 deny 5
               match rpki invalid
              exit
              route-map DN42-EBGP-OUT-V4 deny 8
               match as-path DN42-BOGON-AS
              exit
              route-map DN42-EBGP-OUT-V4 permit 10
               match ip address prefix-list CAFEINA-OWN-V4
              exit
              route-map DN42-EBGP-OUT-V4 permit 20
               match ip address prefix-list DN42-VALID-V4
              exit
              route-map DN42-EBGP-OUT-V4 deny 99
              exit
              !
              route-map DN42-EBGP-OUT-V6 deny 5
               match rpki invalid
              exit
              route-map DN42-EBGP-OUT-V6 deny 8
               match as-path DN42-BOGON-AS
              exit
              route-map DN42-EBGP-OUT-V6 permit 10
               match ipv6 address prefix-list CAFEINA-OWN-V6
              exit
              route-map DN42-EBGP-OUT-V6 permit 20
               match ipv6 address prefix-list DN42-VALID-V6
              exit
              route-map DN42-EBGP-OUT-V6 deny 99
              exit
            ''
        }
        !
        ! Home iBGP route-maps (allow home CAFEINA + private routes into edge RIB; send DN42 down to fw0)
        route-map HOME-IBGP-IN-V4 permit 10
        exit
        route-map HOME-IBGP-OUT-V4 permit 10
         match ip address prefix-list DN42-VALID-V4
        exit
        route-map HOME-IBGP-OUT-V4 deny 99
        exit
        !
        route-map HOME-IBGP-IN-V6 permit 10
        exit
        route-map HOME-IBGP-OUT-V6 permit 10
         match ipv6 address prefix-list DN42-VALID-V6
        exit
        route-map HOME-IBGP-OUT-V6 deny 99
        exit
      '';

      extraBgpGlobalConfig = ''
        !
        ! DN42 eBGP peer-group (RFC 8950 link-local IPv6 MP-BGP)
        neighbor DN42-EBGP peer-group
        neighbor DN42-EBGP capability extended-nexthop
        neighbor DN42-EBGP timers 15 45
        ${dn42FrrNeighborsGlobal}
      '';

      extraBgpIpv4Config = ''
        network ${cfg.ownIpv4Prefix} route-map CAFEINA-ORIGIN
        neighbor DN42-EBGP route-map DN42-EBGP-IN-V4 in
        neighbor DN42-EBGP route-map DN42-EBGP-OUT-V4 out
        neighbor DN42-EBGP send-community both
        neighbor DN42-EBGP maximum-prefix 25000
        ${dn42FrrNeighborsV4}
      '';

      extraBgpIpv6Config = ''
        network ${cfg.ownIpv6Prefix} route-map CAFEINA-ORIGIN
        neighbor DN42-EBGP route-map DN42-EBGP-IN-V6 in
        neighbor DN42-EBGP route-map DN42-EBGP-OUT-V6 out
        neighbor DN42-EBGP send-community both
        neighbor DN42-EBGP maximum-prefix 25000
        ${dn42FrrNeighborsV6}
      '';
    };

    systemd.services.frr = {
      wants = [ "stayrtr-dn42.service" ];
      after = [ "stayrtr-dn42.service" ];
    };
  };
}
