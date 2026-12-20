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
  lib,
  stdenv,
  python3,
  rustPlatform,
  cargo,
  rustc,
  qt6,
  runtimeShell,
  coreutils,
  xdg-utils,
  tor,
  desktop-file-utils,
  mermaid-cli,
  role ? "local-test",
  wikiSource ? null,
}:

let
  projectRoot = ../../..;

  # Read ProgramLiterals.VERSION without importing the application.
  version = lib.elemAt (builtins.match ".*\n    VERSION[ ]*=[ ]*'([^']+)'.*" (
    builtins.readFile (projectRoot + "/src/common/statics.py")
  )) 0;

  launcher = "tfc-${role}";
  needsRelay = role == "relay" || role == "local-test";
  needsHelp = role == "transmitter" || role == "local-test";
  hasWiki = needsHelp && wikiSource != null;

  python = python3.withPackages (
    packages:
    with packages;
    [
      argon2-cffi
      cryptography
      pynacl
      pyserial
      pyside6
    ]
    ++ lib.optionals needsRelay [
      flask
      pysocks
      requests
      stem
    ]
    ++ lib.optional needsHelp markdown-it-py
  );
  runtimePackages = [
    coreutils
    xdg-utils
  ]
  ++ lib.optional needsRelay tor;
in
assert lib.assertOneOf "TFC role" role [
  "transmitter"
  "receiver"
  "relay"
  "local-test"
];
stdenv.mkDerivation {
  pname = launcher;
  inherit version;

  src = lib.fileset.toSource {
    root = projectRoot;
    fileset = lib.fileset.intersection (lib.fileset.unions [
      (projectRoot + "/src")
      (projectRoot + "/assets")
      (projectRoot + "/reed_solomon/Cargo.toml")
      (projectRoot + "/reed_solomon/Cargo.lock")
      (projectRoot + "/reed_solomon/src")
      (projectRoot + "/LICENSE.md")
      (projectRoot + "/LICENSE-3RD-PARTY.md")
      (projectRoot + "/${launcher}.py")
      (projectRoot + "/install/launchers/${launcher}.desktop")
    ]) (lib.fileset.fileFilter (file: !(file.hasExt "pyc")) projectRoot);
  };

  cargoRoot = "reed_solomon";
  cargoDeps = rustPlatform.importCargoLock {
    lockFile = projectRoot + "/reed_solomon/Cargo.lock";
  };

  nativeBuildInputs = [
    cargo
    rustc
    rustPlatform.cargoSetupHook
    qt6.wrapQtAppsHook
  ]
  ++ lib.optional hasWiki mermaid-cli;
  buildInputs = [ qt6.qtbase ];

  # Use the NixOS setuid wrapper for the optional built-in UART scan.
  postPatch = ''
    substituteInPlace src/gui/common/widgets/serial_interface_card.py \
      --replace-fail /usr/bin/pkexec /run/wrappers/bin/pkexec \
      --replace-fail /usr/bin/cat ${lib.getExe' coreutils "cat"}
  '';

  env.PYO3_PYTHON = python.interpreter;
  dontConfigure = true;
  buildPhase = ''
    runHook preBuild
    export CARGO_HOME="$TMPDIR/cargo-home"
    cargo build --manifest-path reed_solomon/Cargo.toml --release --locked --offline
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    appDir="$out/share/tfc"
    desktopFile="$out/share/applications/${launcher}.desktop"
    install -d "$appDir" "$out/bin"
    cp -r src assets LICENSE.md LICENSE-3RD-PARTY.md "${launcher}.py" "$appDir/"
    install -Dm644 reed_solomon/target/release/libreed_solomon.so "$appDir/reed_solomon/libreed_solomon.so"
    install -Dm644 assets/tfc.png "$out/share/pixmaps/tfc.png"
    install -Dm644 "install/launchers/${launcher}.desktop" "$desktopFile"
    sed -i '/^Path=\/opt\/tfc$/d' "$desktopFile"
  ''
  + lib.optionalString (role == "local-test") ''
    substituteInPlace "$desktopFile" \
      --replace-fail '/bin/sh -c "cd /opt/tfc && exec ./venv/bin/python3 ./tfc-local-test.py' \
                     "${runtimeShell} -c \"exec $out/bin/${launcher}"
  ''
  + lib.optionalString (role != "local-test") ''
    substituteInPlace "$desktopFile" \
      --replace-fail '/opt/tfc/venv/bin/python3 /opt/tfc/${launcher}.py' "$out/bin/${launcher}"
  ''
  + lib.optionalString (needsHelp && !hasWiki) ''
    mkdir "$appDir/wiki"
    "${python.interpreter}" -m src.gui.transmitter.help.render_wiki "$appDir/wiki" --legal-only
  ''
  + lib.optionalString hasWiki ''
    wikiDir="$appDir/wiki"
    mkdir "$wikiDir"
    cp "${wikiSource}"/*.md "$wikiDir/"
    for directory in images files; do
      if [ -d "${wikiSource}/$directory" ]; then
        cp -r "${wikiSource}/$directory" "$wikiDir/"
      fi
    done
    chmod -R u+w "$wikiDir"

    # Chromium runs inside the Nix build sandbox.
    mkdir -p "$wikiDir/images/help-mermaid"
    export XDG_CACHE_HOME="$TMPDIR/wiki-cache"
    export XDG_CONFIG_HOME="$TMPDIR/wiki-config"
    export XDG_DATA_HOME="$TMPDIR/wiki-data"
    printf '%s\n' '{"args":["--no-sandbox"]}' > "$TMPDIR/wiki-browser.json"
    for article in "$wikiDir"/*.md; do
      if grep -Eq '^[[:space:]]*(```|:::)mermaid[[:space:]]*$' "$article"; then
        mmdc --input "$article" --output "$article" --artefacts "$wikiDir/images/help-mermaid" \
          --outputFormat png --theme dark --backgroundColor transparent --scale 2 \
          --puppeteerConfigFile "$TMPDIR/wiki-browser.json"
      fi
    done

    "${python.interpreter}" -m src.gui.transmitter.help.render_wiki "$wikiDir" --transmitter
  ''
  + ''
    runHook postInstall
  '';

  # Pass the Qt plugin paths to the Python launcher.
  dontWrapQtApps = true;
  postFixup = ''
    makeQtWrapper "${python.interpreter}" "$out/bin/${launcher}" \
      --chdir "$out/share/tfc" \
      --set PYTHONNOUSERSITE 1 \
      --set PYTHONDONTWRITEBYTECODE 1 \
      --prefix PATH : "${lib.makeBinPath runtimePackages}" \
      --add-flags "$out/share/tfc/${launcher}.py"
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ desktop-file-utils ];
  installCheckPhase = ''
    runHook preInstallCheck
    desktop-file-validate "$out/share/applications/${launcher}.desktop"
  ''
  + lib.optionalString hasWiki ''
    test -s "$out/share/tfc/wiki/Help.html"
  ''
  + ''
    export HOME="$(mktemp -d)"
    QT_QPA_PLATFORM=offscreen "$out/bin/${launcher}" --launch-test
    runHook postInstallCheck
  '';

  meta = {
    description = "Tinfoil Chat onion-routed messaging (${role})";
    homepage = "https://github.com/MarkusOttela/tfc3";
    license = lib.licenses.gpl3Plus;
    mainProgram = launcher;
    platforms = lib.platforms.linux;
  };
}
