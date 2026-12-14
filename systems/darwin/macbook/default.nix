{ hostname, ... }:
{
  networking = {
    computerName = hostname;
    hostName = hostname;
    localHostName = hostname;
  };

  homebrew.casks = [
    "remoteviewer"
  ];
}
