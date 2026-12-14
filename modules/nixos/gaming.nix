# Native Steam gaming stack: Steam, Proton-GE, GameMode, Vulkan tools, and
# virtual controller permissions (uinput/uhid) for Artemis/Moonlight clients.
{ pkgs, user, ... }:
{
  programs.steam = {
    enable = true;
    localNetworkGameTransfers.openFirewall = true;
    extraCompatPackages = [ pkgs.proton-ge-bin ];
    protontricks.enable = true;
  };

  programs.gamemode = {
    enable = true;
    enableRenice = true;
  };

  hardware.steam-hardware.enable = true;
  hardware.uinput.enable = true;

  # Allow virtual DualSense/DualShock/Switch Pro gamepad emulation via /dev/uhid.
  services.udev.extraRules = ''
    KERNEL=="uhid", GROUP="input", MODE="0660", OPTIONS+="static_node=uhid", TAG+="uaccess"
  '';

  users.users.${user.username}.extraGroups = [
    "gamemode"
    "input"
    "uinput"
  ];

  environment.systemPackages = with pkgs; [
    gamescope
    mangohud
    vulkan-tools
  ];
}
