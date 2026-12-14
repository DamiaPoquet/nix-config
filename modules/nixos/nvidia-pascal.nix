# NVIDIA Pascal (GTX 1070 / GP104) driver configuration.
# Pascal was moved to legacy_580 after 590+ dropped Maxwell/Pascal and lacks the
# GSP firmware processor required for NVIDIA's open kernel modules.
{ config, pkgs, ... }:
{
  hardware.graphics = {
    enable = true;
    enable32Bit = true; # Required for Steam & 32-bit Proton/DXVK titles
    extraPackages = with pkgs; [
      nvidia-vaapi-driver
    ];
  };

  services.xserver.videoDrivers = [ "nvidia" ];

  hardware.nvidia = {
    package = config.boot.kernelPackages.nvidiaPackages.legacy_580;

    # MUST remain false on Pascal (GTX 1070): open kernel modules require Turing+ GSP.
    open = false;

    # Required for Wayland / GBM / wlroots / headless NVENC.
    modesetting.enable = true;

    # Keeps the GPU initialized on a headless server without a physical display attached.
    nvidiaPersistenced = true;

    powerManagement.enable = false;
    nvidiaSettings = true;
  };
}
