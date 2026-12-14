# Shared FD.io VPP 26.10 + linux-cp (netns: dataplane) NixOS dataplane module.
# Used symmetrically by both:
#   - `fw0`  (bare-metal Intel X710, `driverMode = "dpdk" | "avf"`, Jumbo MTU 9000)
#   - `edge` (Ginernet Proxmox KVM virtio-net, `driverMode = "virtio-dpdk"`, single-NIC watchdog)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.vppRouter;

  vppPkg =
    if cfg.enableMlx4DualPortFix then
      pkgs.vpp.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./patches/vpp-mlx4-port-id.patch ];
      })
    else
      pkgs.vpp;

  hasJumbo =
    lib.any (iface: iface.mtu > 2048) (lib.attrValues cfg.interfaces)
    || lib.any (iface: lib.any (sub: sub.mtu > 2048) (lib.attrValues iface.vlans)) (
      lib.attrValues cfg.interfaces
    );

  effectiveDataSize =
    if cfg.buffers.dataSize != null then
      cfg.buffers.dataSize
    else if hasJumbo then
      16384
    else
      2048;

  uioDriver = "vfio-pci";

  dpdkDevStanzas = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: iface:
      let
        rssArgs = lib.optionalString (
          iface.numRxQueues != null
        ) "    num-rx-queues ${toString iface.numRxQueues}\n";
        descArgs =
          lib.optionalString (iface.numRxDesc != null) "    num-rx-desc ${toString iface.numRxDesc}\n"
          + lib.optionalString (iface.numTxDesc != null) "    num-tx-desc ${toString iface.numTxDesc}\n";
        fdirArgs = lib.optionalString iface.disableFlowDirector "    devargs flow-director-mode=none\n";
      in
      ''
          dev ${iface.pciAddress} {
            name ${iface.vppName}
        ${rssArgs}${descArgs}${fdirArgs}  }''
    ) (lib.filterAttrs (_: i: i.pciAddress != null) cfg.interfaces)
  );

  startupConf = pkgs.writeText "vpp-startup.conf" ''
    unix {
      nodaemon
      log /var/log/vpp/vpp.log
      full-coredump
      cli-listen /run/vpp/cli.sock
      gid vpp
      exec /etc/vpp/bootstrap.vpp
      ${lib.optionalString (
        cfg.cpu.pollSleepUsec > 0
      ) "poll-sleep-usec ${toString cfg.cpu.pollSleepUsec}"}
    }

    api-trace { on }
    api-segment { gid vpp }
    socksvr { default }

    memory {
      main-heap-size ${cfg.memory.mainHeapSize}
      main-heap-page-size ${if cfg.hugepages2MB > 0 then "default-hugepage" else "4K"}
    }

    cpu {
      main-core ${toString cfg.cpu.mainCore}
      ${lib.optionalString (cfg.cpu.workerCores != [ ])
        "corelist-workers ${lib.concatMapStringsSep "," toString cfg.cpu.workerCores}"
      }
    }

    buffers {
      buffers-per-numa ${toString cfg.buffers.buffersPerNuma}
      default data-size ${toString effectiveDataSize}
      page-size ${if cfg.hugepages2MB > 0 then "default-hugepage" else "4K"}
    }

    statseg {
      size ${cfg.memory.statsegSize}
      page-size ${if cfg.hugepages2MB > 0 then "default-hugepage" else "4K"}
      per-node-counters off
    }

    ${lib.optionalString (!hasJumbo) ''
      ethernet {
        default-mtu 1500
      }
    ''}

    ${lib.optionalString (cfg.driverMode == "dpdk" || cfg.driverMode == "virtio-dpdk") ''
      dpdk {
        uio-driver ${uioDriver}
        ${lib.optionalString (!hasJumbo) "no-multi-seg"}
        decimal-interface-names
      ${dpdkDevStanzas}
      }
    ''}

    linux-cp {
      default netns ${cfg.netns}
      lcp-sync
      lcp-auto-subint
    }

    linux-nl {
      nl-rx-buffer-size 67108864
    }

    plugins {
      path ${vppPkg}/lib/vpp_plugins
      plugin default { disable }
      ${lib.optionalString (
        cfg.driverMode == "dpdk" || cfg.driverMode == "virtio-dpdk"
      ) "plugin dpdk_plugin.so { enable }"}
      plugin tap_plugin.so { enable }
      plugin linux_cp_plugin.so { enable }
      plugin linux_nl_plugin.so { enable }
      plugin acl_plugin.so { enable }
      plugin mss_clamp_plugin.so { enable }
      plugin wireguard_plugin.so { enable }
      plugin crypto_sw_scheduler_plugin.so { enable }
      plugin prom_plugin.so { enable }
      # Intentionally leave ping_plugin.so disabled so ICMP/ICMPv6 echo requests
      # punt through linux-cp into the dataplane netns. VPP's ip6-icmp-echo-request
      # looks up link-local replies in the per-interface IP6-link-local FIB, which
      # only contains fe80::/10 -> dpo-drop on NOARP/P2P WireGuard tunnels (causing
      # 100% packet loss to peers probing our link-local tunnel address).
      ${lib.optionalString cfg.nat44.enable "plugin nat_plugin.so { enable }"}
      ${cfg.extraPluginsConfig}
    }

    logging {
      default-log-level info
      default-syslog-log-level notice
    }
  '';

  mkVirtioNativeLines = lib.concatStringsSep "\n" (
    lib.mapAttrsToList
      (_: iface: ''
        create interface virtio ${iface.pciAddress} if-name ${iface.vppName}
      '')
      (lib.filterAttrs (_: i: cfg.driverMode == "virtio-native" && i.pciAddress != null) cfg.interfaces)
  );

  mkAvfCreateLines = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (_: iface: ''
      create interface avf ${iface.vfPciAddress} num-rx-queues ${
        toString (if iface.numRxQueues != null then iface.numRxQueues else 1)
      }
      set interface name avf-${
        lib.replaceStrings [ ":" "." ] [ "/" "/" ] iface.vfPciAddress
      } ${iface.vppName}
    '') (lib.filterAttrs (_: i: cfg.driverMode == "avf" && i.vfPciAddress != null) cfg.interfaces)
  );

  vrfTableId = vrfName: if vrfName == null then null else cfg.vrfs.${vrfName}.tableId;

  vrfLinuxName =
    vrfName:
    if vrfName == null then
      null
    else if cfg.vrfs.${vrfName}.linuxName != null then
      cfg.vrfs.${vrfName}.linuxName
    else
      vrfName;

  mkVrfTableLines = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (_: vrf: ''
      ip table add ${toString vrf.tableId}
      ip6 table add ${toString vrf.tableId}
    '') cfg.vrfs
  );

  mkLoopbackLines = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      _: lo:
      let
        tid = vrfTableId lo.vrf;
      in
      ''
        create loopback interface instance ${toString lo.instance}
        ${lib.optionalString (tid != null) ''
          set interface ip table loop${toString lo.instance} ${toString tid}
          set interface ip6 table loop${toString lo.instance} ${toString tid}
        ''}
        lcp create loop${toString lo.instance} host-if ${lo.hostIf}
        set interface state loop${toString lo.instance} up
        ${lib.concatMapStringsSep "\n" (
          addr: "set interface ip address loop${toString lo.instance} ${addr}"
        ) lo.addresses}
      ''
    ) cfg.loopbacks
  );

  mkTapLines = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      _: tap:
      let
        tid = vrfTableId tap.vrf;
      in
      ''
        create tap id ${toString tap.id} host-if-name ${tap.hostIf} ${
          lib.optionalString (tap.hostNetns != null) "host-ns ${tap.hostNetns}"
        } num-rx-queues ${toString tap.queues} rx-ring-size ${toString tap.ringSize} tx-ring-size ${toString tap.ringSize} ${lib.optionalString tap.gso "gso"}
        ${lib.optionalString (tid != null) ''
          set interface ip table tap${toString tap.id} ${toString tid}
          set interface ip6 table tap${toString tap.id} ${toString tid}
        ''}
        ${lib.optionalString tap.lcpMirror "lcp create tap${toString tap.id} host-if ${tap.lcpHostIf}"}
        set interface mtu packet ${toString tap.mtu} tap${toString tap.id}
        set interface state tap${toString tap.id} up
        ${lib.concatMapStringsSep "\n" (
          addr: "set interface ip address tap${toString tap.id} ${addr}"
        ) tap.vppAddresses}
      ''
    ) cfg.taps
  );

  mkPhysicalInterfaceLines = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      _: iface:
      let
        tid = vrfTableId iface.vrf;
        rxModeLine =
          if cfg.cpu.rxMode != "polling" then
            "set interface rx-mode ${iface.vppName} ${cfg.cpu.rxMode}"
          else
            "";
        vlanLines = lib.concatStringsSep "\n" (
          lib.mapAttrsToList (_: sub: ''
            create sub-interfaces ${iface.vppName} ${toString sub.vlanId}
            set interface mtu packet ${toString sub.mtu} ${iface.vppName}.${toString sub.vlanId}
            set interface state ${iface.vppName}.${toString sub.vlanId} up
            ${lib.concatMapStringsSep "\n" (
              addr: "set interface ip address ${iface.vppName}.${toString sub.vlanId} ${addr}"
            ) sub.addresses}
          '') iface.vlans
        );
      in
      ''
        ${lib.optionalString (
          iface.macAddress != null
        ) "set interface mac address ${iface.vppName} ${iface.macAddress}"}
        ${lib.optionalString (tid != null) ''
          set interface ip table ${iface.vppName} ${toString tid}
          set interface ip6 table ${iface.vppName} ${toString tid}
        ''}
        set interface mtu packet ${toString iface.mtu} ${iface.vppName}
        lcp create ${iface.vppName} host-if ${iface.hostIf}
        ${rxModeLine}
        set interface state ${iface.vppName} up
        ${lib.concatMapStringsSep "\n" (
          addr: "set interface ip address ${iface.vppName} ${addr}"
        ) iface.addresses}
        ${vlanLines}
      ''
    ) cfg.interfaces
  );

  mkMssClampLines = lib.concatStringsSep "\n" (
    map (
      m:
      "set interface tcp-mss-clamp ${m.interface}"
      + lib.optionalString (m.ip4Mss != null) " ip4 enable ip4-mss ${toString m.ip4Mss}"
      + lib.optionalString (m.ip6Mss != null) " ip6 enable ip6-mss ${toString m.ip6Mss}"
    ) cfg.mssClamps
  );

  mkNat44Lines = lib.optionalString cfg.nat44.enable (
    ''
      nat44 plugin enable sessions ${toString cfg.nat44.maxSessions}
      nat44 forwarding enable
    ''
    + lib.concatMapStringsSep "\n" (addr: "nat44 add address ${addr}") cfg.nat44.addresses
    + "\n"
    + lib.concatMapStringsSep "\n" (
      iface: "nat44 add interface address ${iface}"
    ) cfg.nat44.interfaceAddresses
    + "\n"
    + lib.concatMapStringsSep "\n" (iface: "set interface nat44 in ${iface}") cfg.nat44.insideInterfaces
    + "\n"
    + lib.concatMapStringsSep "\n" (
      iface: "set interface nat44 out ${iface} output-feature"
    ) cfg.nat44.outsideInterfaces
    + "\n"
    + lib.concatMapStringsSep "\n" (
      pf:
      let
        protos =
          if pf.protocol == "tcp_udp" then
            [
              "tcp"
              "udp"
            ]
          else
            [ pf.protocol ];
      in
      lib.concatMapStringsSep "\n" (
        proto:
        if pf.externalInterface != null then
          "nat44 add static mapping ${proto} local ${pf.localAddress} ${toString pf.localPort} external ${pf.externalInterface} ${toString pf.externalPort}"
        else
          "nat44 add static mapping ${proto} local ${pf.localAddress} ${toString pf.localPort} external ${pf.externalAddress} ${toString pf.externalPort}"
      ) protos
    ) cfg.nat44.portForwards
  );

  mkRouteLines = lib.concatStringsSep "\n" (
    map (
      r:
      let
        tableArg = lib.optionalString (r.table != null) "table ${toString r.table} ";
        isV6 = lib.hasInfix ":" r.prefix;
      in
      if r.lookupInTable != null then
        "ip route add ${tableArg}${r.prefix} via ${if isV6 then "ip6" else "ip4"}-lookup-in-table ${toString r.lookupInTable}"
      else
        "ip route add ${tableArg}${r.prefix} via ${r.via} ${
          lib.optionalString (r.interface != null) r.interface
        }"
    ) cfg.staticRoutes
  );

  bootstrapVpp = pkgs.writeText "bootstrap.vpp" ''
    set logging class linux-cp rate-limit 1000 level warn syslog-level notice

    lcp default netns ${cfg.netns}
    lcp lcp-sync on
    lcp lcp-auto-subint on

    ${mkVrfTableLines}
    ${mkAvfCreateLines}
    ${mkVirtioNativeLines}
    ${mkLoopbackLines}
    ${mkPhysicalInterfaceLines}
    ${mkTapLines}
    ${mkRouteLines}
    ${mkNat44Lines}
    ${mkMssClampLines}
    ${cfg.extraBootstrapConfig}
  '';

  # Stage-2 deterministic PCI binder (never runs in stage-1 initrd so remote LUKS SSH works).
  bindScript = pkgs.writeShellScript "vpp-pci-bind" ''
    set -euo pipefail

    ${lib.optionalString (cfg.driverMode == "virtio-dpdk" || cfg.driverMode == "virtio-native") ''
      ${pkgs.kmod}/bin/modprobe vfio-pci || true
      if [ -w /sys/module/vfio/parameters/enable_unsafe_noiommu_mode ]; then
        echo 1 > /sys/module/vfio/parameters/enable_unsafe_noiommu_mode
      fi
    ''}
    ${lib.optionalString (cfg.driverMode == "dpdk" || cfg.driverMode == "avf") ''
      ${pkgs.kmod}/bin/modprobe vfio-pci || true
    ''}

    bind_pci() {
      local bdf="$1"
      local target_drv="$2"
      local cur_drv=""
      if [ -L "/sys/bus/pci/devices/$bdf/driver" ]; then
        cur_drv="$(basename "$(readlink -f "/sys/bus/pci/devices/$bdf/driver")")"
      fi
      if [ "$cur_drv" = "$target_drv" ]; then
        return 0
      fi
      if [ -n "$cur_drv" ]; then
        echo "$bdf" > "/sys/bus/pci/devices/$bdf/driver/unbind"
      fi
      echo "$target_drv" > "/sys/bus/pci/devices/$bdf/driver_override"
      echo "$bdf" > "/sys/bus/pci/drivers_probe"
    }

    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        _: iface:
        if cfg.driverMode == "avf" && iface.pciAddress != null && iface.vfPciAddress != null then
          ''
            # Create SR-IOV VF on Intel X710 PF for VPP native avf_plugin.so
            if [ "$(cat "/sys/bus/pci/devices/${iface.pciAddress}/sriov_numvfs")" -lt 1 ]; then
              echo 1 > "/sys/bus/pci/devices/${iface.pciAddress}/sriov_numvfs"
              sleep 1
            fi
            pf_if="$(ls "/sys/bus/pci/devices/${iface.pciAddress}/net" | head -n1)"
            ${pkgs.iproute2}/bin/ip link set "$pf_if" up
            ${pkgs.iproute2}/bin/ip link set "$pf_if" vf 0 trust on spoofchk off
            ${lib.optionalString (
              iface.macAddress != null
            ) ''${pkgs.iproute2}/bin/ip link set "$pf_if" vf 0 mac ${iface.macAddress}''}
            bind_pci "${iface.vfPciAddress}" "vfio-pci"
          ''
        else if iface.pciAddress != null then
          ''
            bind_pci "${iface.pciAddress}" "${uioDriver}"
          ''
        else
          ""
      ) cfg.interfaces
    )}
  '';

  # Anti-lockout rollback script (critical for single-NIC KVM VPS like Ginernet `edge`).
  rollbackScript = pkgs.writeShellScript "vpp-pci-rollback" ''
    set -euo pipefail
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        _: iface:
        lib.optionalString (iface.pciAddress != null && iface.kernelFallbackDriver != null) ''
          bdf="${iface.pciAddress}"
          if [ -L "/sys/bus/pci/devices/$bdf/driver" ]; then
            cur_drv="$(basename "$(readlink -f "/sys/bus/pci/devices/$bdf/driver")")"
            if [ "$cur_drv" != "${iface.kernelFallbackDriver}" ]; then
              echo "$bdf" > "/sys/bus/pci/devices/$bdf/driver/unbind" || true
            fi
          fi
          echo "${iface.kernelFallbackDriver}" > "/sys/bus/pci/devices/$bdf/driver_override" || true
          echo "$bdf" > "/sys/bus/pci/drivers_probe" || true
        ''
      ) cfg.interfaces
    )}
    ${pkgs.systemd}/bin/systemctl restart systemd-networkd.service || true
  '';

  # Runtime post-start script injecting WireGuard keys/PSKs from sops-nix (/run/secrets/*)
  # and applying host-side TAP addressing + optional single-NIC dead-man gateway healthcheck.
  postStartScript = pkgs.writeShellScript "vpp-post-start" ''
    set -euo pipefail

    # Wait for VPP CLI socket to come up (bail fast if VPP exited)
    for _ in $(seq 1 50); do
      if [ -S /run/vpp/cli.sock ]; then
        break
      fi
      if ! ${pkgs.procps}/bin/pgrep -x vpp >/dev/null 2>&1; then
        echo "ERROR: vpp exited before /run/vpp/cli.sock became ready" >&2
        exit 1
      fi
      sleep 0.2
    done
    if [ ! -S /run/vpp/cli.sock ]; then
      echo "ERROR: timed out waiting for /run/vpp/cli.sock" >&2
      exit 1
    fi

    # Wait for `exec /etc/vpp/bootstrap.vpp` to finish creating and addressing loopbacks &
    # physical interfaces before running WireGuard `set interface unnumbered ... use loop0` or ACLs.
    ${lib.concatMapStringsSep "\n"
      (ifName: ''
        for _ in $(seq 1 50); do
          if ${vppPkg}/bin/vppctl show interface addr ${ifName} 2>/dev/null | grep -q "L3 "; then
            break
          fi
          sleep 0.2
        done
      '')
      (
        (map (l: "loop${toString l.instance}") (
          lib.filter (l: l.addresses != [ ]) (lib.attrValues cfg.loopbacks)
        ))
        ++ (map (i: i.vppName) (lib.filter (i: i.addresses != [ ]) (lib.attrValues cfg.interfaces)))
      )
    }

    # Ensure Linux VRF devices & l3mdev sysctls exist idempotently (works on both boot & live switch)
    ${lib.optionalString (cfg.vrfs != { }) ''
      ${pkgs.iproute2}/bin/ip netns exec ${cfg.netns} ${pkgs.procps}/bin/sysctl -w \
        net.ipv4.tcp_l3mdev_accept=1 \
        net.ipv4.udp_l3mdev_accept=1 \
        net.ipv4.raw_l3mdev_accept=1 >/dev/null 2>&1 || true
    ''}
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: vrf:
        let
          lname = vrfLinuxName name;
          tid = toString vrf.tableId;
        in
        ''
          if ! ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link show dev ${lname} >/dev/null 2>&1; then
            ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link add ${lname} type vrf table ${tid}
          fi
          ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link set dev ${lname} up
          ${lib.concatMapStringsSep "\n" (
            addr: "${pkgs.iproute2}/bin/ip -n ${cfg.netns} addr replace ${addr} dev ${lname}"
          ) vrf.loopbackAddresses}
          ${lib.optionalString vrf.createInHostNetns ''
            if ! ${pkgs.iproute2}/bin/ip link show dev ${lname} >/dev/null 2>&1; then
              ${pkgs.iproute2}/bin/ip link add ${lname} type vrf table ${tid}
            fi
            ${pkgs.iproute2}/bin/ip link set dev ${lname} up
          ''}
        ''
      ) cfg.vrfs
    )}

    # Enslave VRF-bound loopbacks, physical interfaces, and mirrored taps in `netns: dataplane`
    # and re-assert their addresses (Linux 6.x strips global IPv6 addresses on VRF enslavement).
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        _: lo:
        let
          lname = vrfLinuxName lo.vrf;
        in
        lib.optionalString (lname != null) ''
          for _ in $(seq 1 50); do
            if ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link show dev ${lo.hostIf} >/dev/null 2>&1; then
              break
            fi
            sleep 0.2
          done
          ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link set dev ${lo.hostIf} master ${lname}
          ${lib.concatMapStringsSep "\n" (addr: ''
            ${pkgs.iproute2}/bin/ip -n ${cfg.netns} addr replace ${addr} dev ${lo.hostIf}
            ${vppPkg}/bin/vppctl set interface ip address loop${toString lo.instance} ${addr} || true
          '') lo.addresses}
        ''
      ) cfg.loopbacks
    )}
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        _: iface:
        let
          lname = vrfLinuxName iface.vrf;
        in
        lib.optionalString (lname != null) ''
          for _ in $(seq 1 50); do
            if ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link show dev ${iface.hostIf} >/dev/null 2>&1; then
              break
            fi
            sleep 0.2
          done
          ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link set dev ${iface.hostIf} master ${lname}
          ${lib.concatMapStringsSep "\n" (
            addr: "${pkgs.iproute2}/bin/ip -n ${cfg.netns} addr replace ${addr} dev ${iface.hostIf}"
          ) iface.addresses}
        ''
      ) cfg.interfaces
    )}
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        _: tap:
        let
          lname = vrfLinuxName tap.vrf;
        in
        lib.optionalString (lname != null && tap.lcpMirror) ''
          for _ in $(seq 1 50); do
            if ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link show dev ${tap.lcpHostIf} >/dev/null 2>&1; then
              break
            fi
            sleep 0.2
          done
          ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link set dev ${tap.lcpHostIf} master ${lname}
          ${lib.concatMapStringsSep "\n" (addr: ''
            ${pkgs.iproute2}/bin/ip -n ${cfg.netns} addr replace ${addr} dev ${tap.lcpHostIf}
            ${vppPkg}/bin/vppctl set interface ip address tap${toString tap.id} ${addr} || true
          '') tap.vppAddresses}
        ''
      ) cfg.taps
    )}

    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: wg:
        let
          wgTid = vrfTableId wg.vrf;
          wgLname = vrfLinuxName wg.vrf;
          peerCmds = lib.concatMapStringsSep "\n" (
            peer:
            let
              allowedArgs = lib.concatMapStringsSep " " (cidr: "allowed-ip ${cidr}") peer.allowedIps;
              epAddr = if peer.endpoint != null then peer.endpoint else "0.0.0.0";
              epPort = if peer.dstPort != null then toString peer.dstPort else "51820";
              kaArg = lib.optionalString (
                peer.persistentKeepalive != null
              ) "persistent-keepalive ${toString peer.persistentKeepalive}";
            in
            if peer.presharedKeyFile != null then
              ''
                if [ -r "${peer.presharedKeyFile}" ]; then
                  PSK="$(tr -d '\r\n' < "${peer.presharedKeyFile}")"
                  ${vppPkg}/bin/vppctl wireguard peer add "$WG_IF" preshared-key "$PSK" public-key "${peer.publicKey}" endpoint ${epAddr} ${allowedArgs} dst-port ${epPort} ${kaArg}
                else
                  echo "WARNING: missing PSK file ${peer.presharedKeyFile} for WireGuard peer ${
                    peer.description or peer.publicKey
                  }" >&2
                fi
              ''
            else
              ''
                ${vppPkg}/bin/vppctl wireguard peer add "$WG_IF" public-key "${peer.publicKey}" endpoint ${epAddr} ${allowedArgs} dst-port ${epPort} ${kaArg}
              ''
          ) wg.peers;
        in
        ''
          # Configure VPP native WireGuard interface `${name}` from runtime secret
          if [ -r "${wg.privateKeyFile}" ]; then
            PRIVKEY="$(tr -d '\r\n' < "${wg.privateKeyFile}")"
            WG_IF="$(${vppPkg}/bin/vppctl wireguard create listen-port ${toString wg.listenPort} private-key "$PRIVKEY" src ${wg.srcAddress} | tr -d '\r\n ')"
            ${lib.optionalString (wgTid != null) ''
              ${vppPkg}/bin/vppctl set interface ip table "$WG_IF" ${toString wgTid}
              ${vppPkg}/bin/vppctl set interface ip6 table "$WG_IF" ${toString wgTid}
            ''}
            ${vppPkg}/bin/vppctl set interface mtu packet ${toString wg.mtu} "$WG_IF"
            ${lib.optionalString wg.lcpTun ''
              ${vppPkg}/bin/vppctl lcp create "$WG_IF" host-if ${wg.hostIf} tun
            ''}
            ${lib.optionalString (wg.lcpTun && wgLname != null) ''
              ${pkgs.iproute2}/bin/ip -n ${cfg.netns} link set dev ${wg.hostIf} master ${wgLname}
            ''}
            ${vppPkg}/bin/vppctl set interface state "$WG_IF" up
            ${lib.optionalString (wg.unnumberedFrom != null) ''
              ${vppPkg}/bin/vppctl set interface unnumbered "$WG_IF" use ${wg.unnumberedFrom}
            ''}
            ${lib.concatMapStringsSep "\n" (
              addr: ''${vppPkg}/bin/vppctl set interface ip address "$WG_IF" ${addr}''
            ) wg.addresses}
            ${lib.optionalString (wg.ip4Mss != null || wg.ip6Mss != null) (
              ''${vppPkg}/bin/vppctl set interface tcp-mss-clamp "$WG_IF"''
              + lib.optionalString (wg.ip4Mss != null) " ip4 enable ip4-mss ${toString wg.ip4Mss}"
              + lib.optionalString (wg.ip6Mss != null) " ip6 enable ip6-mss ${toString wg.ip6Mss}"
            )}
            ${peerCmds}
            ${lib.optionalString (wg.lcpTun && wg.linuxLinkLocal != null) ''
              ${vppPkg}/bin/vppctl set interface ip address "$WG_IF" ${lib.head (lib.splitString "/" wg.linuxLinkLocal)}/128 || true
              ${pkgs.iproute2}/bin/ip -n ${cfg.netns} addr flush dev ${wg.hostIf} scope link || true
              ${pkgs.iproute2}/bin/ip -n ${cfg.netns} addr replace ${wg.linuxLinkLocal} dev ${wg.hostIf} || true
            ''}
            ${lib.optionalString (wg.peerLinkLocal != null) ''
              ${vppPkg}/bin/vppctl ip route add ${
                lib.optionalString (wgTid != null) "table ${toString wgTid} "
              }${wg.peerLinkLocal}/128 via "$WG_IF" || true
            ''}
          else
            echo "WARNING: skipping WireGuard tunnel ${name}; missing privateKeyFile ${wg.privateKeyFile}" >&2
          fi
        ''
      ) cfg.wireguardTunnels
    )}

    # Configure Linux-side addresses & routes on VPP tapv2 interfaces
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        _: tap:
        let
          ipPrefix =
            if tap.hostNetns != null then
              "${pkgs.iproute2}/bin/ip -n ${tap.hostNetns}"
            else
              "${pkgs.iproute2}/bin/ip";
          hVrfName = vrfLinuxName tap.hostVrf;
          hVrfTid = vrfTableId tap.hostVrf;
          hTableArg = lib.optionalString (hVrfTid != null) " table ${toString hVrfTid}";
        in
        ''
          for _ in $(seq 1 50); do
            if ${ipPrefix} link show dev ${tap.hostIf} >/dev/null 2>&1; then
              break
            fi
            sleep 0.2
          done
          ${lib.optionalString (hVrfName != null) ''
            ${ipPrefix} link set dev ${tap.hostIf} master ${hVrfName}
          ''}
          ${ipPrefix} link set dev ${tap.hostIf} mtu ${toString tap.mtu} up || true
          ${lib.concatMapStringsSep "\n" (
            addr: "${ipPrefix} addr replace ${addr} dev ${tap.hostIf}"
          ) tap.hostAddresses}
          ${lib.concatMapStringsSep "\n" (
            route: "${ipPrefix} route replace ${route}${hTableArg}"
          ) tap.hostRoutes}
          ${lib.concatMapStringsSep "\n" (
            route6: "${ipPrefix} -6 route replace ${route6}${hTableArg}"
          ) tap.hostRoutes6}
        ''
      ) cfg.taps
    )}

    # Apply Linux routes inside `netns: dataplane` (mirrored to VPP via linux-nl & required for sshd-dataplane/FRR/Unbound)
    ${lib.optionalString (cfg.netnsRoutes != [ ] || cfg.netnsRoutes6 != [ ]) ''
      sleep 2
    ''}
    ${lib.concatMapStringsSep "\n" (
      route: "${pkgs.iproute2}/bin/ip -n ${cfg.netns} route replace ${route} || true"
    ) cfg.netnsRoutes}
    ${lib.concatMapStringsSep "\n" (
      route6: "${pkgs.iproute2}/bin/ip -n ${cfg.netns} -6 route replace ${route6} || true"
    ) cfg.netnsRoutes6}

    # Apply stateful VPP ACLs (acl_plugin) if configured
    ${cfg.extraPostStartScript}
  '';
in
{
  options.services.vppRouter = {
    enable = lib.mkEnableOption "FD.io VPP 26.10 + linux-cp userspace vector router dataplane";

    netns = lib.mkOption {
      type = lib.types.str;
      default = "dataplane";
      description = "Linux network namespace where VPP linux-cp TAP/TUN interfaces and FRR run.";
    };

    driverMode = lib.mkOption {
      type = lib.types.enum [
        "dpdk"
        "avf"
        "virtio-dpdk"
        "virtio-native"
      ];
      default = "dpdk";
      description = "NIC attachment mode: DPDK vfio-pci PF (`dpdk`), Intel X710 SR-IOV VF native AVF (`avf`), KVM virtio via DPDK (`virtio-dpdk`), or VPP native PCI virtio over vfio-pci noiommu (`virtio-native`, recommended on KVM).";
    };

    enableMlx4DualPortFix = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Patch VPP 26.10 net_mlx4 with interface_number_from_port_id=1 for dual-port Mellanox ConnectX-3 (MCX354A-FCBT).";
    };

    enableRollbackWatchdog = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Automatically restore kernel NIC driver + systemd-networkd if VPP stops or loses upstream gateway reachability (recommended on single-NIC cloud VPSes).";
    };

    watchdogGateway = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Upstream IPv4/IPv6 gateway pinged inside `netns` 45s after VPP starts; failure triggers rollback.";
    };

    enableDataplaneSsh = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Run a dedicated OpenSSH daemon inside `netns` so the router is reachable in-band via loop0 / LIPs.";
    };

    hugepages2MB = lib.mkOption {
      type = lib.types.int;
      default = 2048;
      description = "Number of 2 MiB hugepages reserved for VPP (2048 = 4 GiB for bare-metal; 512 = 1 GiB for 4 GB VPS).";
    };

    cpu = {
      mainCore = lib.mkOption {
        type = lib.types.int;
        default = 0;
      };
      workerCores = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ 1 ];
      };
      isolatedCpus = lib.mkOption {
        type = lib.types.listOf lib.types.int;
        default = [ ];
        description = "CPU IDs (worker physical cores + their SMT siblings) excluded from Linux scheduling via isolcpus/nohz_full/rcu_nocbs.";
      };
      rxMode = lib.mkOption {
        type = lib.types.enum [
          "polling"
          "adaptive"
          "interrupt"
        ];
        default = "adaptive";
      };
      pollSleepUsec = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = "Optional microsecond sleep in VPP main loop (e.g. 100 on shared KVM hypervisors).";
      };
    };

    memory = {
      mainHeapSize = lib.mkOption {
        type = lib.types.str;
        default = "1G";
      };
      statsegSize = lib.mkOption {
        type = lib.types.str;
        default = "256M";
      };
    };

    buffers = {
      buffersPerNuma = lib.mkOption {
        type = lib.types.int;
        default = 65536;
      };
      dataSize = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        description = "Packet buffer size in bytes (defaults to 16384 automatically when any interface uses Jumbo MTU > 2048, else 2048).";
      };
    };

    vrfs = lib.mkOption {
      default = { };
      description = "Dedicated VPP FIB tables & Linux VRF devices (1-to-1 tableId mapping via linux-nl).";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            tableId = lib.mkOption {
              type = lib.types.int;
              description = "Numeric VPP IPv4/IPv6 FIB table ID and Linux VRF routing table ID (e.g. 42).";
            };
            linuxName = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional Linux VRF device name (defaults to attribute name, e.g. vrf-dn42).";
            };
            createInHostNetns = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Also create a matching Linux VRF device in the default host network namespace.";
            };
            loopbackAddresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Optional VRF-local IP addresses bound directly to the Linux VRF device in netns (e.g. 127.0.0.42/32 for per-VRF RPKI).";
            };
          };
        }
      );
    };

    loopbacks = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            instance = lib.mkOption { type = lib.types.int; };
            hostIf = lib.mkOption { type = lib.types.str; };
            vrf = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional VRF name from services.vppRouter.vrfs.";
            };
            addresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
          };
        }
      );
    };

    interfaces = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            pciAddress = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            vfPciAddress = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            kernelFallbackDriver = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            vppName = lib.mkOption { type = lib.types.str; };
            hostIf = lib.mkOption { type = lib.types.str; };
            vrf = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            mtu = lib.mkOption {
              type = lib.types.int;
              default = 1500;
            };
            macAddress = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            numRxQueues = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            numRxDesc = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            numTxDesc = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            disableFlowDirector = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            addresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            vlans = lib.mkOption {
              default = { };
              type = lib.types.attrsOf (
                lib.types.submodule {
                  options = {
                    vlanId = lib.mkOption { type = lib.types.int; };
                    mtu = lib.mkOption {
                      type = lib.types.int;
                      default = 1500;
                    };
                    addresses = lib.mkOption {
                      type = lib.types.listOf lib.types.str;
                      default = [ ];
                    };
                  };
                }
              );
            };
          };
        }
      );
    };

    taps = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            id = lib.mkOption { type = lib.types.int; };
            hostIf = lib.mkOption { type = lib.types.str; };
            hostNetns = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            lcpMirror = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            lcpHostIf = lib.mkOption {
              type = lib.types.str;
              default = "host0";
            };
            vrf = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional VRF name from services.vppRouter.vrfs for the VPP + dataplane-netns side of this tap.";
            };
            hostVrf = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional VRF name from services.vppRouter.vrfs for the host-netns side of this tap.";
            };
            queues = lib.mkOption {
              type = lib.types.int;
              default = 2;
            };
            ringSize = lib.mkOption {
              type = lib.types.int;
              default = 1024;
            };
            gso = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            mtu = lib.mkOption {
              type = lib.types.int;
              default = 1500;
            };
            vppAddresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            hostAddresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            hostRoutes = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            hostRoutes6 = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
          };
        }
      );
    };

    staticRoutes = lib.mkOption {
      default = [ ];
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            prefix = lib.mkOption { type = lib.types.str; };
            table = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional VPP FIB table ID (defaults to table 0).";
            };
            via = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            interface = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            lookupInTable = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional inter-VRF route leak target table ID (emits `via ip4/ip6-lookup-in-table <id>`).";
            };
          };
        }
      );
    };

    netnsRoutes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "IPv4 routes installed in Linux `netns` (mirrored into VPP via linux-nl and used by sshd-dataplane/FRR/Unbound).";
    };

    netnsRoutes6 = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "IPv6 routes installed in Linux `netns` (mirrored into VPP via linux-nl and used by sshd-dataplane/FRR/Unbound).";
    };

    mssClamps = lib.mkOption {
      default = [ ];
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            interface = lib.mkOption { type = lib.types.str; };
            ip4Mss = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            ip6Mss = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
          };
        }
      );
    };

    nat44 = {
      enable = lib.mkEnableOption "VPP NAT44-ED (Endpoint-Dependent NAT with hairpinning)";
      maxSessions = lib.mkOption {
        type = lib.types.int;
        default = 1000000;
      };
      translationHashBuckets = lib.mkOption {
        type = lib.types.int;
        default = 1048576;
      };
      translationHashMemory = lib.mkOption {
        type = lib.types.int;
        default = 268435456;
      };
      userHashBuckets = lib.mkOption {
        type = lib.types.int;
        default = 1024;
      };
      maxTranslationsPerUser = lib.mkOption {
        type = lib.types.int;
        default = 10000;
      };
      addresses = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      interfaceAddresses = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      insideInterfaces = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      outsideInterfaces = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      portForwards = lib.mkOption {
        default = [ ];
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              description = lib.mkOption {
                type = lib.types.str;
                default = "";
              };
              protocol = lib.mkOption {
                type = lib.types.enum [
                  "tcp"
                  "udp"
                  "tcp_udp"
                ];
              };
              externalInterface = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
              };
              externalAddress = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
              };
              externalPort = lib.mkOption { type = lib.types.int; };
              localAddress = lib.mkOption { type = lib.types.str; };
              localPort = lib.mkOption { type = lib.types.int; };
            };
          }
        );
      };
    };

    wireguardTunnels = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            listenPort = lib.mkOption { type = lib.types.int; };
            privateKeyFile = lib.mkOption { type = lib.types.str; };
            srcAddress = lib.mkOption { type = lib.types.str; };
            hostIf = lib.mkOption { type = lib.types.str; };
            vrf = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional VRF name for the inner/overlay WireGuard dataplane (outer UDP underlay stays in table 0).";
            };
            lcpTun = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            mtu = lib.mkOption {
              type = lib.types.int;
              default = 1420;
            };
            ip4Mss = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = 1380;
            };
            ip6Mss = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = 1360;
            };
            unnumberedFrom = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional VPP interface (e.g. loop0) from which this WireGuard TUN borrows its IPv4 address.";
            };
            addresses = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
            linuxLinkLocal = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            peerLinkLocal = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Remote peer link-local IPv6 address (installs /128 route via wgX to stack VPP WireGuard TX adjacency).";
            };
            peers = lib.mkOption {
              default = [ ];
              type = lib.types.listOf (
                lib.types.submodule {
                  options = {
                    description = lib.mkOption {
                      type = lib.types.str;
                      default = "";
                    };
                    publicKey = lib.mkOption { type = lib.types.str; };
                    presharedKeyFile = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                    };
                    endpoint = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                    };
                    dstPort = lib.mkOption {
                      type = lib.types.nullOr lib.types.int;
                      default = null;
                    };
                    allowedIps = lib.mkOption { type = lib.types.listOf lib.types.str; };
                    persistentKeepalive = lib.mkOption {
                      type = lib.types.nullOr lib.types.int;
                      default = null;
                    };
                  };
                }
              );
            };
          };
        }
      );
    };

    extraPluginsConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };

    extraBootstrapConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };

    extraPostStartScript = lib.mkOption {
      type = lib.types.lines;
      default = "";
    };
  };

  config = lib.mkIf cfg.enable {
    # Disable NetworkManager and desktop firewall defaults from modules/nixos/default.nix
    networking.networkmanager.enable = lib.mkForce false;
    networking.useNetworkd = true;
    systemd.network.wait-online.enable = false;
    networking.useDHCP = false;
    networking.firewall.enable = lib.mkForce false;

    users.groups.vpp = { };

    environment.systemPackages = [
      vppPkg
      pkgs.dpdk
      pkgs.ethtool
      pkgs.iproute2
      pkgs.tcpdump
      pkgs.pciutils
      pkgs.numactl
    ];

    boot.kernelModules = [
      "tun"
      "vrf"
      "mpls_router"
      "vfio-pci"
    ];

    boot.extraModprobeConfig = ''
      # Unlock third-party SFP+ optics/DACs on Intel X710 (i40e)
      options i40e allow_unsupported_sfp=1
    ''
    + lib.optionalString (cfg.driverMode == "virtio-dpdk" || cfg.driverMode == "virtio-native") ''
      # Enable VFIO no-IOMMU mode for Proxmox KVM virtio-net MSI-X support in VPP
      options vfio enable_unsafe_noiommu_mode=1
    ''
    + lib.optionalString cfg.enableMlx4DualPortFix ''
      # Force ConnectX-3 VPI (MCX354A-FCBT) dual ports to Ethernet mode & enable DPDK mlx4
      options mlx4_core port_type_array=2,2 log_num_mgm_entry_size=-1
    '';

    boot.kernelParams =
      lib.optionals (cfg.driverMode == "dpdk" || cfg.driverMode == "avf") [
        "intel_iommu=on"
        "iommu=pt"
      ]
      ++ lib.optionals (cfg.cpu.isolatedCpus != [ ]) (
        let
          cpuList = lib.concatMapStringsSep "," toString cfg.cpu.isolatedCpus;
        in
        [
          "isolcpus=${cpuList}"
          "nohz_full=${cpuList}"
          "rcu_nocbs=${cpuList}"
        ]
      )
      ++ lib.optional cfg.enableMlx4DualPortFix "mlx4_core.log_num_mgm_entry_size=-1";

    boot.kernel.sysctl = {
      "vm.nr_hugepages" = cfg.hugepages2MB;
      "vm.max_map_count" = 65536;
      # IPng 64 MiB Netlink buffers prevent route sync drops on BGP table bursts
      "net.core.rmem_default" = 67108864;
      "net.core.wmem_default" = 67108864;
      "net.core.rmem_max" = 67108864;
      "net.core.wmem_max" = 67108864;
      "net.core.netdev_max_backlog" = 16384;
      "net.core.default_qdisc" = "fq";
      "net.ipv4.tcp_congestion_control" = "bbr";
      "net.ipv4.ip_forward" = 1;
      "net.ipv6.conf.all.forwarding" = 1;
      "net.ipv4.conf.all.rp_filter" = 0;
      "net.ipv4.conf.default.rp_filter" = 0;
      "net.ipv4.tcp_l3mdev_accept" = 1;
      "net.ipv4.udp_l3mdev_accept" = 1;
      "net.ipv4.raw_l3mdev_accept" = 1;
    };

    environment.etc."vpp/startup.conf".source = startupConf;
    environment.etc."vpp/bootstrap.vpp".source = bootstrapVpp;

    # IPng-style persistent named network namespace `/var/run/netns/dataplane`
    systemd.services.netns-dataplane = {
      description = "VPP linux-cp network namespace (${cfg.netns})";
      after = [
        "systemd-sysctl.service"
        "network-pre.target"
      ];
      before = [
        "network.target"
        "network-online.target"
        "vpp.service"
      ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = [
          "-${pkgs.iproute2}/bin/ip netns delete ${cfg.netns}"
          "${pkgs.coreutils}/bin/mkdir -p /etc/netns/${cfg.netns} /var/run/netns"
          "${pkgs.writeShellScript "netns-resolv-conf" ''
            if [ ! -s /etc/netns/${cfg.netns}/resolv.conf ]; then
              printf 'nameserver 1.1.1.1\nnameserver 2606:4700:4700::1111\n' > /etc/netns/${cfg.netns}/resolv.conf
            fi
          ''}"
          "${pkgs.iproute2}/bin/ip netns add ${cfg.netns}"
          "${pkgs.iproute2}/bin/ip -n ${cfg.netns} link set lo up"
          "${pkgs.iproute2}/bin/ip netns exec ${cfg.netns} ${pkgs.procps}/bin/sysctl -w net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1 net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.default.rp_filter=0 net.ipv4.tcp_l3mdev_accept=1 net.ipv4.udp_l3mdev_accept=1 net.ipv4.raw_l3mdev_accept=1 net.mpls.platform_labels=1048575"
        ];
        ExecStop = "-${pkgs.iproute2}/bin/ip netns delete ${cfg.netns}";
      };
    };

    systemd.services.vpp = {
      description = "FD.io Vector Packet Processor (VPP 26.10)";
      requires = [ "netns-dataplane.service" ];
      after = [
        "netns-dataplane.service"
        "systemd-sysctl.service"
        "sops-nix.service"
      ];
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [
        startupConf
        bootstrapVpp
      ];
      serviceConfig = {
        Type = "simple";
        RuntimeDirectory = "vpp";
        RuntimeDirectoryMode = "0775";
        LogsDirectory = "vpp";
        Group = "vpp";
        LimitMEMLOCK = "infinity";
        LimitNOFILE = 65536;
        ExecStartPre = "${bindScript}";
        ExecStart = "${vppPkg}/bin/vpp -c /etc/vpp/startup.conf";
        ExecStartPost = "${postStartScript}";
        ExecStopPost = lib.mkIf cfg.enableRollbackWatchdog "${rollbackScript}";
        # On single-NIC remote VPSes with rollback enabled, stay rolled back on failure instead of
        # re-binding the NIC in an infinite crash loop.
        Restart = if cfg.enableRollbackWatchdog then "no" else "on-failure";
        RestartSec = "3s";
      };
    };

    # Dead-man gateway watchdog for single-NIC cloud VPSes (`edge`)
    systemd.services.vpp-wan-watchdog =
      lib.mkIf (cfg.enableRollbackWatchdog && cfg.watchdogGateway != null)
        {
          description = "VPP single-NIC gateway reachability watchdog";
          after = [ "vpp.service" ];
          requires = [ "vpp.service" ];
          wantedBy = [ "vpp.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = pkgs.writeShellScript "vpp-wan-watchdog" ''
              set -euo pipefail
              sleep 15
              for attempt in $(seq 1 6); do
                if ${pkgs.iproute2}/bin/ip netns exec ${cfg.netns} ${pkgs.iputils}/bin/ping -c 1 -W 3 "${cfg.watchdogGateway}" >/dev/null 2>&1 \
                  && ${pkgs.systemd}/bin/systemctl is-active --quiet sshd-dataplane.service; then
                  echo "VPP WAN watchdog OK: ${cfg.watchdogGateway} reachable in ${cfg.netns} and sshd-dataplane active"
                  exit 0
                fi
                sleep 5
              done
              echo "ERROR: ${cfg.watchdogGateway} unreachable after 45s; stopping VPP to trigger kernel NIC rollback!" >&2
              ${pkgs.systemd}/bin/systemctl stop vpp.service
              exit 1
            '';
          };
        };

    # Dedicated OpenSSH listener inside `netns: dataplane` (matching IPng Part 7)
    systemd.services.sshd-dataplane = lib.mkIf cfg.enableDataplaneSsh {
      description = "OpenSSH Daemon (${cfg.netns} network namespace)";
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
        NetworkNamespacePath = "/var/run/netns/${cfg.netns}";
        ExecStartPre = "${pkgs.openssh}/bin/sshd -t -f /etc/ssh/sshd_config";
        ExecStart = "${pkgs.openssh}/bin/sshd -D -f /etc/ssh/sshd_config -o PidFile=/run/sshd-dataplane.pid";
        ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
        KillMode = "process";
        Restart = "on-failure";
      };
    };
  };
}
