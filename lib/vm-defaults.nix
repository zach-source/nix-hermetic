{ lib, ... }:
{
  # mkDefault so a caller's node or defaults module can override any of these.
  documentation.enable = lib.mkDefault false;
  documentation.man.enable = lib.mkDefault false;
  documentation.doc.enable = lib.mkDefault false;
  documentation.info.enable = lib.mkDefault false;
  programs.command-not-found.enable = lib.mkDefault false;
  fonts.fontconfig.enable = lib.mkDefault false;
  virtualisation.memorySize = lib.mkDefault 1536;
  virtualisation.cores = lib.mkDefault 2;
}
