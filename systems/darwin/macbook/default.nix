{ hostname, inputs, ... }:
{
  networking = {
    computerName = hostname;
    hostName = hostname;
    localHostName = hostname;
  };

  nix-homebrew.taps = {
    "stablyai/homebrew-orca" = inputs.homebrew-orca;
  };

  homebrew.casks = [
    "remoteviewer"
    "stablyai/orca/orca"
  ];
}
