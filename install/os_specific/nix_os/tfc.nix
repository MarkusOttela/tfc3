# TFC - Onion-routed, endpoint secure messaging system
# Copyright (C) 2013-2027  Markus Ottela
#
# This file is part of TFC.
#
# TFC is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# TFC is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
# PURPOSE. See the GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with TFC. If not, see <https://www.gnu.org/licenses/>.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.tfc;
in
{
  options.programs.tfc = {
    enable = lib.mkEnableOption "Tinfoil Chat";

    role = lib.mkOption {
      type = lib.types.enum [
        "transmitter"
        "receiver"
        "relay"
        "local-test"
      ];
      default = "local-test";
      description = "TFC role to install on this computer.";
    };

    wikiSource = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        TFC wiki checkout containing Help.md, images and attachments.
        Transmitter and local-test builds render it for offline Help.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      (pkgs.callPackage ./package.nix { inherit (cfg) role wikiSource; })
    ];
  };
}
