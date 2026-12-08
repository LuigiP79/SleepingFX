#!/bin/zsh
# Builds SleepingFX in release and packs it into a drag-to-install DMG.
# Usage: ./make_dmg.sh   → build/SleepingFX-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")"

./build.sh release
APP="build/release/SleepingFX.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/SleepingFX-$VERSION.dmg"
STAGE="build/dmg"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/SleepingFX.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/First launch · Primera vez.txt" <<'TXT'
SleepingFX – installation

1. Drag SleepingFX to the Applications folder.

2. Open it from Applications. As it is not signed with a paid Apple certificate,
   macOS will say it cannot verify it. Close that message.

3. Go to System Settings → Privacy & Security and, at the very bottom, click
   "Open Anyway" next to the SleepingFX message. Confirm with your password or
   Touch ID.

   Or, in the Terminal:
   xattr -dr com.apple.quarantine /Applications/SleepingFX.app

4. A waveform icon appears in the menu bar and a welcome window shows the three
   steps: choose the outputs to process, allow audio capture, choose a plugin.

Full tutorial: https://github.com/LuigiP79/SleepingFX#tutorial-from-zero-to-listening-through-your-plugins

--------------------------------------------------------------------------------

SleepingFX – instalación

1. Arrastra SleepingFX a la carpeta Aplicaciones.

2. Ábrela desde Aplicaciones. Como no está firmada con un certificado de Apple de
   pago, macOS dirá que no puede comprobarla. Cierra ese aviso.

3. Ve a Ajustes del Sistema → Privacidad y seguridad y, abajo del todo, pulsa
   «Abrir igualmente» junto al aviso de SleepingFX. Confirma con tu contraseña
   o Touch ID.

   O bien, en la Terminal:
   xattr -dr com.apple.quarantine /Applications/SleepingFX.app

4. Aparece un icono de onda en la barra de menús y una ventana de bienvenida con
   los tres pasos: elegir las salidas, permitir la captura de audio y elegir un
   plugin.

Tutorial completo: https://github.com/LuigiP79/SleepingFX/blob/main/README.es.md#tutorial-de-cero-a-escuchar-con-tus-plugins
TXT

hdiutil create -volname "SleepingFX $VERSION" -srcfolder "$STAGE" -fs HFS+ \
  -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Built $DMG"
shasum -a 256 "$DMG"
