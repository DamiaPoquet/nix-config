# Headless Wayland (Sway) + PipeWire virtual audio sink + Sunshine (NVENC/CUDA)
# with dynamic client-resolution matching for Artemis / Moonlight clients.
{ pkgs, user, ... }:
let
  sunshineSwayResize = pkgs.writeShellApplication {
    name = "sunshine-sway-resize";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      sway
    ];
    text = ''
      action="''${1:-apply}"

      # Discover active Sway IPC socket when invoked from Sunshine prep-cmd.
      if [[ -z "''${SWAYSOCK:-}" || ! -S "''${SWAYSOCK:-}" ]]; then
        runtime_dir="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        for sock in "$runtime_dir"/sway-ipc.*.sock; do
          if [[ -S "$sock" ]]; then
            export SWAYSOCK="$sock"
            break
          fi
        done
      fi

      if [[ -z "''${SWAYSOCK:-}" || ! -S "''${SWAYSOCK:-}" ]]; then
        echo "sunshine-sway-resize: no active Sway IPC socket found" >&2
        exit 1
      fi

      # Ensure HEADLESS-1 exists before configuring its mode.
      output_name="$(swaymsg -t get_outputs | jq -r '[.[] | select(.name | startswith("HEADLESS-"))][0].name // empty')"
      if [[ -z "$output_name" ]]; then
        swaymsg create_output
        output_name="$(swaymsg -t get_outputs | jq -r '[.[] | select(.name | startswith("HEADLESS-"))][0].name // "HEADLESS-1"')"
      fi

      case "$action" in
        apply)
          width="''${SUNSHINE_CLIENT_WIDTH:-1920}"
          height="''${SUNSHINE_CLIENT_HEIGHT:-1080}"
          fps="''${SUNSHINE_CLIENT_FPS:-60}"

          if [[ ! "$width" =~ ^[0-9]+$ || ! "$height" =~ ^[0-9]+$ || ! "$fps" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
            echo "sunshine-sway-resize: invalid mode parameters (''${width}x''${height}@''${fps})" >&2
            exit 1
          fi

          swaymsg output "$output_name" mode --custom "''${width}x''${height}@''${fps}Hz" enable
          ;;
        reset)
          swaymsg output "$output_name" mode --custom 1920x1080@60Hz enable
          ;;
        *)
          echo "Usage: sunshine-sway-resize [apply|reset]" >&2
          exit 1
          ;;
      esac
    '';
  };

  headlessSwayConfig = pkgs.writeText "sway-headless.conf" ''
    xwayland enable

    default_border none
    default_floating_border none

    output HEADLESS-1 mode --custom 1920x1080@60Hz

    set $mod Mod4
    bindsym $mod+Return exec ${pkgs.foot}/bin/foot
    bindsym $mod+d exec ${pkgs.fuzzel}/bin/fuzzel
    bindsym $mod+Shift+q kill

    # Propagate Wayland/XWayland/Sway session environment into systemd --user,
    # then bring up graphical-session.target so Sunshine binds cleanly.
    exec ${pkgs.dbus}/bin/dbus-update-activation-environment --systemd WAYLAND_DISPLAY DISPLAY SWAYSOCK XDG_CURRENT_DESKTOP XDG_SESSION_TYPE
    exec ${pkgs.systemd}/bin/systemctl --user import-environment WAYLAND_DISPLAY DISPLAY SWAYSOCK XDG_CURRENT_DESKTOP XDG_SESSION_TYPE && ${pkgs.systemd}/bin/systemctl --user start graphical-session.target
  '';
in
{
  # Headless PipeWire audio stack with a persistent virtual null sink + dummy clock
  # driver so Steam/games always have an audio target with no physical speakers/HDMI.
  security.rtkit.enable = true;

  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    wireplumber.enable = true;
    socketActivation = false;

    extraConfig.pipewire."99-sunshine-sink" = {
      "context.objects" = [
        {
          factory = "spa-node-factory";
          args = {
            "factory.name" = "support.node.driver";
            "node.name" = "Dummy-Driver";
            "priority.driver" = 8000;
          };
        }
        {
          factory = "adapter";
          args = {
            "factory.name" = "support.null-audio-sink";
            "node.name" = "sunshine-sink";
            "node.description" = "Sunshine Virtual Sink";
            "media.class" = "Audio/Sink";
            "audio.position" = "FL,FR";
            "priority.session" = 1500;
          };
        }
      ];
    };
  };

  systemd.user.services.wireplumber.wantedBy = [ "default.target" ];

  # Headless Sway Wayland session running on the NVIDIA GTX 1070 without a monitor
  # or display manager. Uses GLES2 renderer to avoid NVIDIA Vulkan DMA-BUF modifier bugs.
  systemd.user.services.sway-headless = {
    description = "Headless Sway Wayland Compositor for Remote Streaming";
    after = [
      "pipewire.service"
      "wireplumber.service"
    ];
    wantedBy = [ "default.target" ];

    environment = {
      WLR_BACKENDS = "headless";
      WLR_LIBINPUT_NO_DEVICES = "1";
      WLR_RENDERER = "gles2";
      WLR_NO_HARDWARE_CURSORS = "1";
      WLR_RENDER_DRM_DEVICE = "/dev/dri/renderD128";
      GBM_BACKEND = "nvidia-drm";
      __GLX_VENDOR_LIBRARY_NAME = "nvidia";
      XDG_CURRENT_DESKTOP = "sway";
      XDG_SESSION_TYPE = "wayland";
    };

    serviceConfig = {
      ExecStart = "${pkgs.sway}/bin/sway --unsupported-gpu -c ${headlessSwayConfig}";
      ExecStopPost = "-${pkgs.systemd}/bin/systemctl --user stop graphical-session.target";
      Restart = "on-failure";
      RestartSec = "3s";
    };
  };

  xdg.portal = {
    enable = true;
    wlr.enable = true;
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
    config.sway = {
      default = [ "gtk" ];
      "org.freedesktop.impl.portal.Screenshot" = [ "wlr" ];
      "org.freedesktop.impl.portal.ScreenCast" = [ "wlr" ];
    };
  };

  # Declarative Sunshine service (Artemis/Moonlight host) compiled with CUDA/NVENC.
  # Note: capSysAdmin = false works cleanly with wlr capture + uinput group and avoids
  # AT_SECURE / Steam privilege conflicts.
  services.sunshine = {
    enable = true;
    autoStart = true;
    openFirewall = true;
    capSysAdmin = false;
    package = pkgs.sunshine.override {
      cudaSupport = true;
    };

    settings = {
      capture = "wlr";
      encoder = "nvenc";
      nvenc_preset = 4;
      audio_sink = "sunshine-sink";
    };

    applications = {
      env = {
        PATH = "$(PATH):$(HOME)/.local/bin";
      };
      apps = [
        {
          name = "Steam Big Picture";
          prep-cmd = [
            {
              do = "${sunshineSwayResize}/bin/sunshine-sway-resize apply";
              undo = "${sunshineSwayResize}/bin/sunshine-sway-resize reset";
            }
          ];
          detached = [
            "${pkgs.steam}/bin/steam -gamepadui"
          ];
          auto-detach = true;
          wait-all = true;
        }
        {
          name = "Desktop (Headless Sway)";
          prep-cmd = [
            {
              do = "${sunshineSwayResize}/bin/sunshine-sway-resize apply";
              undo = "${sunshineSwayResize}/bin/sunshine-sway-resize reset";
            }
          ];
        }
      ];
    };
  };

  users.users.${user.username}.extraGroups = [
    "audio"
    "input"
    "uinput"
    "video"
  ];

  environment.systemPackages = with pkgs; [
    foot
    fuzzel
    sunshineSwayResize
    sway
    wl-clipboard
  ];
}
