{ hostname, ... }:
{
  networking = {
    computerName = hostname;
    hostName = hostname;
    localHostName = hostname;
  };

  # Add host-specific packages or casks here, e.g.:
  # homebrew.casks = [ "docker" "1password" ];
}
