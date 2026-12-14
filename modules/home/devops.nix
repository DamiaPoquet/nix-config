{ pkgs, ... }:
{
  home.packages = with pkgs; [
    age
    ansible
    ansible-lint
    awscli2
    cilium-cli
    fluxcd
    kubectl
    kubernetes-helm
    kustomize
    openbao
    opentofu
    operator-sdk
    sops
    talosctl
    vault
  ];
}
