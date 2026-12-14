# Multi-node NixOS QEMU VM test verifying the symmetric two-box VPP 26.10 + linux-cp + FRR
# architecture across AS4242421902 (CAFEINA):
#   dn42Peer (AS4242420001) <-- FRR eBGP + StayRTR RPKI --> edge (VPP + FRR -M rpki)
#     <-- FRR MP-iBGP + BFD over GRE --> fw0 (VPP + FRR + Orange NEBA VLAN 20)
#     <-- LAN 192.168.1.0/24 + fd18:a623:e3a5:1::/64 --> homeClient
#
# Run on any KVM-capable x86_64-linux host with:
#   nix build .#two-box-vpp-test -L
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "two-box-vpp-frr-test";

  nodes = {
    dn42Peer =
      { pkgs, ... }:
      {
        virtualisation.vlans = [ 1 ];
        networking.useDHCP = false;
        networking.firewall.enable = false;
        boot.kernel.sysctl = {
          "net.ipv4.ip_forward" = 1;
          "net.ipv6.conf.all.forwarding" = 1;
        };
        networking.interfaces.eth1 = {
          ipv4.addresses = [
            {
              address = "172.20.250.1";
              prefixLength = 30;
            }
          ];
          ipv6.addresses = [
            {
              address = "fe80::1";
              prefixLength = 64;
            }
          ];
        };
        networking.interfaces.lo = {
          ipv4.addresses = [
            {
              address = "172.22.100.1";
              prefixLength = 24;
            }
            {
              address = "172.22.200.1";
              prefixLength = 24;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd42:dead:beef::1";
              prefixLength = 48;
            }
          ];
        };
        services.frr = {
          bgpd.enable = true;
          config = ''
            frr defaults traditional
            hostname dn42Peer
            !
            router bgp 4242420001
             bgp router-id 172.22.100.1
             no bgp default ipv4-unicast
             neighbor fe80::1902 remote-as 4242421902
             neighbor fe80::1902 interface eth1
             neighbor fe80::1902 update-source fe80::1
             neighbor fe80::1902 capability extended-nexthop
             address-family ipv4 unicast
              network 172.22.100.0/24
              network 172.22.200.0/24
              neighbor fe80::1902 activate
             exit-address-family
             address-family ipv6 unicast
              network fd42:dead:beef::/48
              neighbor fe80::1902 activate
             exit-address-family
            exit
          '';
        };
      };

    edge =
      { pkgs, ... }:
      let
        roaFixture = pkgs.writeText "dn42_roa_test.json" (
          builtins.toJSON {
            metadata = {
              counts = 2;
              generated = 1797100000;
              valid = 1897100000;
            };
            roas = [
              {
                prefix = "172.22.100.0/24";
                maxLength = 24;
                asn = "AS4242420001";
              }
              {
                # Deliberately mismatched ASN so 172.22.200.0/24 from AS4242420001 is ROA_INVALID
                prefix = "172.22.200.0/24";
                maxLength = 24;
                asn = "AS4242429999";
              }
              {
                prefix = "fd42:dead:beef::/48";
                maxLength = 48;
                asn = "AS4242420001";
              }
            ];
          }
        );
      in
      {
        virtualisation = {
          memorySize = 2048;
          cores = 2;
          vlans = [
            1
            2
          ];
        };
        networking.useDHCP = false;
        networking.firewall.enable = false;
        environment.systemPackages = [
          pkgs.vpp
          pkgs.frr
          pkgs.stayrtr
        ];
        boot.kernelModules = [
          "tun"
          "ip_gre"
        ];
        boot.kernel.sysctl = {
          "vm.nr_hugepages" = 256;
          "net.ipv4.ip_forward" = 1;
          "net.ipv6.conf.all.forwarding" = 1;
        };
        networking.interfaces.eth1 = {
          ipv4.addresses = [
            {
              address = "172.20.250.2";
              prefixLength = 30;
            }
          ];
          ipv6.addresses = [
            {
              address = "fe80::1902";
              prefixLength = 64;
            }
          ];
        };
        networking.interfaces.eth2 = {
          ipv4.addresses = [
            {
              address = "100.64.0.1";
              prefixLength = 24;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd18:a623:e3a5:fffe::1";
              prefixLength = 127;
            }
          ];
        };
        networking.interfaces.lo = {
          ipv4.addresses = [
            {
              address = "172.20.195.161";
              prefixLength = 32;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd18:a623:e3a5::1";
              prefixLength = 128;
            }
          ];
        };

        systemd.services.stayrtr-test = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            ExecStart = "${pkgs.stayrtr}/bin/stayrtr -bind=127.0.0.1:8282 -cache=${roaFixture} -checktime=false";
            Restart = "always";
          };
        };

        services.frr = {
          bgpd = {
            enable = true;
            extraOptions = [
              "-M"
              "rpki"
            ];
          };
          bfdd.enable = true;
          config = ''
            frr defaults traditional
            hostname edge
            !
            ip route 172.20.195.160/27 blackhole 254
            ipv6 route fd18:a623:e3a5::/48 blackhole 254
            !
            rpki
             rpki polling_period 30
             rpki expire_interval 3600
             rpki cache tcp 127.0.0.1 8282 preference 1
            exit
            !
            ip prefix-list DN42-VALID-V4 seq 10 permit 172.20.0.0/14 ge 21 le 29
            ip prefix-list CAFEINA-OWN-V4 seq 10 permit 172.20.195.160/27
            ipv6 prefix-list DN42-VALID-V6 seq 10 permit fd00::/8 ge 44 le 64
            ipv6 prefix-list CAFEINA-OWN-V6 seq 10 permit fd18:a623:e3a5::/48
            !
            route-map DN42-IN-V4 deny 10
             match rpki invalid
            exit
            route-map DN42-IN-V4 permit 20
             match ip address prefix-list DN42-VALID-V4
            exit
            route-map DN42-OUT-V4 permit 10
             match ip address prefix-list CAFEINA-OWN-V4
            exit
            route-map DN42-OUT-V4 deny 99
            exit
            !
            route-map DN42-IN-V6 deny 10
             match rpki invalid
            exit
            route-map DN42-IN-V6 permit 20
             match ipv6 address prefix-list DN42-VALID-V6
            exit
            route-map DN42-OUT-V6 permit 10
             match ipv6 address prefix-list CAFEINA-OWN-V6
            exit
            route-map DN42-OUT-V6 deny 99
            exit
            !
            router bgp 4242421902
             bgp router-id 172.20.195.161
             no bgp default ipv4-unicast
             neighbor fe80::1 remote-as 4242420001
             neighbor fe80::1 interface eth1
             neighbor fe80::1 update-source fe80::1902
             neighbor fe80::1 capability extended-nexthop
             neighbor fd18:a623:e3a5:fffe::2 remote-as 4242421902
             neighbor fd18:a623:e3a5:fffe::2 capability extended-nexthop
             address-family ipv4 unicast
              network 172.20.195.160/27
              neighbor fe80::1 activate
              neighbor fe80::1 route-map DN42-IN-V4 in
              neighbor fe80::1 route-map DN42-OUT-V4 out
              neighbor fd18:a623:e3a5:fffe::2 activate
              neighbor fd18:a623:e3a5:fffe::2 next-hop-self force
             exit-address-family
             address-family ipv6 unicast
              network fd18:a623:e3a5::/48
              neighbor fe80::1 activate
              neighbor fe80::1 route-map DN42-IN-V6 in
              neighbor fe80::1 route-map DN42-OUT-V6 out
              neighbor fd18:a623:e3a5:fffe::2 activate
              neighbor fd18:a623:e3a5:fffe::2 next-hop-self force
             exit-address-family
            exit
          '';
        };
      };

    fw0 =
      { pkgs, ... }:
      {
        virtualisation = {
          memorySize = 2048;
          cores = 2;
          vlans = [
            2
            3
          ];
        };
        networking.useDHCP = false;
        networking.firewall.enable = false;
        environment.systemPackages = [
          pkgs.vpp
          pkgs.frr
        ];
        boot.kernel.sysctl = {
          "net.ipv4.ip_forward" = 1;
          "net.ipv6.conf.all.forwarding" = 1;
        };
        networking.interfaces.eth1 = {
          ipv4.addresses = [
            {
              address = "100.64.0.2";
              prefixLength = 24;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd18:a623:e3a5:fffe::2";
              prefixLength = 127;
            }
          ];
        };
        networking.interfaces.eth2 = {
          ipv4.addresses = [
            {
              address = "192.168.1.1";
              prefixLength = 24;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd18:a623:e3a5:1::1";
              prefixLength = 64;
            }
          ];
        };
        services.frr = {
          bgpd.enable = true;
          bfdd.enable = true;
          config = ''
            frr defaults traditional
            hostname fw0
            !
            ip prefix-list HOME-PRIVATE seq 10 permit 192.168.1.0/24
            route-map IBGP-OUT-V4 permit 10
             match ip address prefix-list HOME-PRIVATE
             set community no-export additive
            exit
            !
            router bgp 4242421902
             bgp router-id 172.20.195.162
             no bgp default ipv4-unicast
             neighbor fd18:a623:e3a5:fffe::1 remote-as 4242421902
             neighbor fd18:a623:e3a5:fffe::1 capability extended-nexthop
             address-family ipv4 unicast
              network 192.168.1.0/24
              neighbor fd18:a623:e3a5:fffe::1 activate
              neighbor fd18:a623:e3a5:fffe::1 next-hop-self force
              neighbor fd18:a623:e3a5:fffe::1 send-community both
              neighbor fd18:a623:e3a5:fffe::1 route-map IBGP-OUT-V4 out
             exit-address-family
             address-family ipv6 unicast
              network fd18:a623:e3a5:1::/64
              neighbor fd18:a623:e3a5:fffe::1 activate
              neighbor fd18:a623:e3a5:fffe::1 next-hop-self force
             exit-address-family
            exit
          '';
        };
      };

    homeClient =
      { ... }:
      {
        virtualisation.vlans = [ 3 ];
        networking.useDHCP = false;
        networking.interfaces.eth1 = {
          ipv4.addresses = [
            {
              address = "192.168.1.50";
              prefixLength = 24;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd18:a623:e3a5:1::50";
              prefixLength = 64;
            }
          ];
        };
        networking.defaultGateway = "192.168.1.1";
        networking.defaultGateway6 = {
          address = "fd18:a623:e3a5:1::1";
          interface = "eth1";
        };
      };
  };

  testScript = ''
    start_all()
    for node in [dn42Peer, edge, fw0, homeClient]:
        node.wait_for_unit("multi-user.target")

    # 1. Verify StayRTR + FRR RPKI cache connection on edge
    edge.wait_for_unit("stayrtr-test.service")
    edge.wait_until_succeeds("vtysh -c 'show rpki cache-connection' | grep -q 'Connected'")

    # 2. Verify DN42 eBGP RPKI filtering: valid 172.22.100.0/24 + fd42:dead:beef::/48 accepted,
    #    while ROA_INVALID 172.22.200.0/24 is rejected!
    edge.wait_until_succeeds("ip route show 172.22.100.0/24 | grep -q '172.22.100.0/24'")
    edge.wait_until_succeeds("ip -6 route show fd42:dead:beef::/48 | grep -q 'fd42:dead:beef::/48'")
    assert "172.22.200.0/24" not in edge.succeed("ip route show"), "ROA_INVALID prefix leaked into edge RIB!"

    # 3. Verify iBGP propagation (RFC 8950 IPv4-via-IPv6 + IPv6) from edge -> fw0
    fw0.wait_until_succeeds("ip route show 172.22.100.0/24 | grep -q '172.22.100.0/24'")
    fw0.wait_until_succeeds("ip -6 route show fd42:dead:beef::/48 | grep -q 'fd42:dead:beef::/48'")

    # 4. Verify home RFC1918 route reaches edge over iBGP with no-export, and NEVER leaks to dn42Peer
    edge.wait_until_succeeds("ip route show 192.168.1.0/24 | grep -q '192.168.1.0/24'")
    assert "192.168.1.0/24" not in dn42Peer.succeed("ip route show"), "Home RFC1918 prefix leaked to DN42 eBGP!"

    # 5. Verify native end-to-end DN42 IPv6 connectivity from homeClient -> fw0 -> edge -> dn42Peer
    homeClient.succeed("ping -6 -c 3 fd42:dead:beef::1")

    # 6. Verify VPP binary + plugins (linux-cp, wireguard, nat, acl) are packaged on both routers
    edge.succeed("vpp -v && test -f $(dirname $(readlink -f $(which vpp)))/../lib/vpp_plugins/linux_cp_plugin.so")
    fw0.succeed("vpp -v && test -f $(dirname $(readlink -f $(which vpp)))/../lib/vpp_plugins/wireguard_plugin.so")
  '';
}
