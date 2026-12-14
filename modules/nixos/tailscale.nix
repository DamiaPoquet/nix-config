# Tailscale VPN tuned for low-latency Artemis/Sunshine streaming, SSH, and libvirt.
{ ... }:
{
  services.tailscale = {
    enable = true;
    # Opens UDP 41641 for direct P2P WireGuard traversal (avoids DERP relay latency).
    openFirewall = true;
  };

  networking.firewall = {
    # Required so Tailscale packets are not dropped by strict reverse-path filtering.
    checkReversePath = "loose";
    # Allows SSH, Sunshine/Artemis (47984-48010), and qemu+ssh:// over Tailscale.
    trustedInterfaces = [ "tailscale0" ];
  };
}
