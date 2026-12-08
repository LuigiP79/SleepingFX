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
ln -s /Applications "$STAGE/Aplicaciones"
cat > "$STAGE/Cómo abrirla la primera vez.txt" <<'TXT'
SleepingFX – instalación

1. Arrastra SleepingFX a la carpeta Aplicaciones.

2. Ábrela desde Aplicaciones. Como no está firmada con un certificado de Apple de
   pago, macOS dirá que no puede comprobarla. Cierra ese aviso.

3. Ve a Ajustes del Sistema → Privacidad y seguridad y, abajo del todo, pulsa
   «Abrir igualmente» junto al aviso de SleepingFX. Confirma con tu contraseña
   o Touch ID.

   O bien, en la Terminal:
   xattr -dr com.apple.quarantine /Applications/SleepingFX.app

4. Aparece un icono de onda en la barra de menús. En «Dispositivos procesados»
   marca la salida de audio que quieres procesar y acepta el permiso de audio.

Tutorial completo: https://github.com/LuigiP79/SleepingFX#tutorial-de-cero-a-escuchar-con-tus-plugins
TXT

hdiutil create -volname "SleepingFX $VERSION" -srcfolder "$STAGE" -fs HFS+ \
  -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Built $DMG"
shasum -a 256 "$DMG"
