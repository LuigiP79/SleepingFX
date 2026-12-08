# Cómo funciona SleepingFX

Notas técnicas para quien quiera entender el código, depurarlo o contribuir. Para usar la app
basta con el [README](../README.es.md) ([en inglés](../README.md)).

## Camino del audio

```
apps ──► salida elegida (stream de salida) ──► [captura, mutedWhenTapped]
                                                     │
            agregado privado (reloj de la salida, captura con drift compensation)
                                                     │
                          IOProc (hilo de tiempo real, C/ObjC)
              captura → plugin 1 → plugin 2 → plugin 3 → salida elegida
```

- **Captura** (`Audio/CaptureSession.swift`). Crea un `CATapDescription` del stream de salida
  del dispositivo, excluyendo el propio proceso de SleepingFX, con
  `muteBehavior = .mutedWhenTapped`: el audio original se silencia y solo suena el procesado.
  Si esa captura por dispositivo falla, usa una captura global estéreo. Apple llama a esta API
  *process taps* (macOS 14.2+).
- **Agregado privado.** Combina la salida (dispositivo principal y reloj) con la captura. Las
  entradas propias del dispositivo se desactivan con `kAudioDevicePropertyIOProcStreamUsage`,
  así que no se pide el micrófono. El mapeo de canales lo calcula una función pura,
  `CaptureSession.makeRouting`, que tiene tests.
- **IOProc** (`Audio/SFXIOEngine.m`). No usa locks ni reserva memoria. Copia en seco los
  canales que no procesa y desentrelaza el par estéreo preferido de la salida. Llama al
  `AURenderBlock` de cada plugin en trozos de como mucho el máximo que acepta ese plugin
  (`maximumFramesToRender`). Además:
  - sustituye NaN o Inf por silencio;
  - si un render falla, deja pasar el audio sin procesar;
  - los plugins se cambian en caliente con intercambios atómicos.
- **Cadena.** Tres ranuras en serie, cada una con su puntero atómico y su bypass. Cada plugin
  lee el resultado del anterior y escribe en otro búfer (alternando entre dos). Las ranuras
  vacías o en bypass se saltan y los NaN/Inf se limpian tras cada plugin, para que uno
  defectuoso no estropee al siguiente. Cambiar el plugin de una ranura no interrumpe las otras.
- **Plugins** (`Plugin/PluginHost.swift`). `AUAudioUnit.instantiate` en el hilo principal (los
  plugins JUCE lo necesitan), con formato estéreo Float32 no entrelazado. La interfaz sale de
  `requestViewController`, con una ventana por ranura. El estado (`fullState`) se guarda en
  `~/Library/Application Support/SleepingFX/PluginStates/`:
  - `slot<N>-<tipo-subtipo-fabricante>.plist` para cada ranura;
  - `<tipo-subtipo-fabricante>.plist` con el último estado de ese plugin, que se usa al ponerlo
    en una ranura nueva.

  Se guarda al cambiar de plugin, al cerrar su ventana, cada 30 s si ha cambiado y al salir.
- **Mover de ranura** (`Audio/SFXIOEngine+Slots.swift`, `AppModel.moveSlot`). Intercambia los
  render blocks y el bypass de dos ranuras en el motor sin parar el audio, y con ellos los
  archivos de estado de cada ranura y las ventanas abiertas.
- **Presets y cadena por salida** (`Plugin/ChainStore.swift`). Un `ChainSnapshot` guarda, por
  ranura, el plugin, el bypass y su `fullState`, en un plist binario:
  - `Presets/<nombre>.plist`, los presets que guarda el usuario (eliminar los manda a la
    Papelera);
  - `OutputChains/<nombre (modelo)>.plist`, la cadena de cada salida cuando está activada «Una
    cadena distinta para cada salida». La clave usa el nombre y el modelo, no el UID, para que
    la misma interfaz en otro puerto USB comparta cadena.

  Al cambiar de salida, `switchChainForCurrentOutput` guarda la cadena de la salida que se deja
  y aplica la de la que llega, si tiene.
- **Por dispositivo** (`App/AppModel.swift`). Escucha la salida por defecto y, en el
  dispositivo, la frecuencia de muestreo, la configuración de streams, el par estéreo preferido
  y si sigue vivo. Los cambios se agrupan (0,3 s) y se aplican en serie:
  - si la salida está en la lista, se monta la sesión; si no, se desmonta y el audio queda
    intacto;
  - un cambio de frecuencia reconstruye la sesión y prepara los plugins a la nueva frecuencia.
- **Atajos** (`Support/HotKeys.swift`). `RegisterEventHotKey` de Carbon: funcionan en todo el
  sistema sin permiso de Accesibilidad. macOS 15+ rechaza los atajos globales que solo llevan ⌥
  o ⌥⇧, por eso se exige ⌘ o ⌃ (o una tecla F sola).

## Aviso de clipping

El IOProc mide en cada ciclo el pico de entrada (lo capturado) y el de salida (lo que sale de la
cadena) con `vDSP_maxmgv`, sin locks. `AppModel` los lee y pone a cero cada 2 s. Si el pico de
salida pasa de 1,0 (0 dBFS; exactamente 1,0 no cuenta), se anota la hora, el pico y si la
entrada ya pasaba de 1,0 («ya venía así») o no («lo suben los plugins»). El icono cambia durante
unos 4 s y el menú muestra la última vez; el registro lo anota como mucho una vez por minuto.

No se toca el audio: dentro de la cadena todo va en Float32 y no clipea; el recorte ocurre en la
conversión del driver al formato entero del conversor.

## Aviso de versiones nuevas

`Support/UpdateChecker.swift` pide `https://api.github.com/repos/LuigiP79/SleepingFX/releases/latest`
una vez al día (si está activado; 20 s después de arrancar y luego cada 6 h comprueba si toca).
Compara `tag_name` con `CFBundleShortVersionString` por números (1.10.0 > 1.9.2). Solo manda
la cabecera `User-Agent: SleepingFX/<versión>`, con una sesión efímera (sin cookies ni caché en
disco). Es la única conexión de red de la app.

## Idiomas

La interfaz está en inglés y español. Los textos se escriben en inglés en el código y ese texto
es la clave de traducción:

- `L("Processing: %@", nombre)` para textos con formato y `L("…")` para el resto. Las etiquetas
  fijas de SwiftUI (`Text("…")`, `Button("…")`, `Toggle("…")`, `Menu("…")`, `LabeledContent("…")`,
  `Link("…")`) usan la misma tabla.
- Nunca se interpola dentro de un texto traducible: se usa `%@` y se pasan textos.
- Las traducciones están en `SleepingFX/Resources/<idioma>.lproj/Localizable.strings`, y las
  del aviso de permisos en `InfoPlist.strings`. El inglés es el idioma base y el de reserva.
- `Tools/check_localization.py` avisa de textos sin traducir, traducciones que ya no se usan y
  marcadores `%@` que no coinciden. Pásalo antes de cada commit que toque textos.

Para añadir un idioma: copia `es.lproj` con el código del idioma (por ejemplo `fr.lproj`),
traduce los valores, añádelo a `CFBundleLocalizations` en `Info.plist` y a la lista que comprueba
el self-test. Los mensajes del registro y de los self-tests no se traducen.

## Robustez

- Las llamadas a Core Audio van fuera del hilo principal y tienen tiempo límite, así que el menú
  no se cuelga aunque un dispositivo deje de responder.
- Si falla el montaje, se reintenta a los 1, 2, 4, 8 y 16 s.
- Un *watchdog* detecta si el IOProc deja de avanzar o si cambia el layout, y reconstruye la
  sesión (como mucho 5 veces cada 2 min).
- La sesión se desmonta al dormir y se vuelve a montar al despertar.
- Si la app se cierra mal dos veces seguidas, el siguiente arranque no carga los plugins
  automáticamente, por si alguno era la causa.
- Si SleepingFX se cierra o se cuelga, macOS destruye la captura y el agregado (son del
  proceso) y el audio vuelve a la normalidad.

**Latencia total aproximada** = 2 × buffer + latencia de salida del dispositivo + latencia de
los plugins. Con 512 muestras a 48 kHz son algo más de 21 ms más los plugins.

## Limitaciones conocidas

- Solo se procesa el par estéreo preferido de la salida (normalmente 1-2). El resto de canales
  pasa sin procesar.
- El orden de la cadena es el de las ranuras (se reordena con «Mover a ▸»). Siempre tres ranuras.
- La app se firma *ad hoc*. macOS trata cada compilación como una app nueva y vuelve a pedir el
  permiso de audio. Firmando con un certificado propio (por ejemplo, con tu Apple ID en Xcode)
  el permiso se conserva entre compilaciones.
- El arranque al iniciar sesión (`SMAppService`) funciona mejor con la app en /Applications.

## Compilar

`build.sh` compila directamente con `swiftc` y `clang` (universal arm64 + x86_64, destino
macOS 14.2). No usa `xcodebuild`, así que basta con las Command Line Tools.

```bash
./build.sh release      # o debug
```
```bash
./make_dmg.sh           # compila en release y crea build/SleepingFX-<versión>.dmg
```

La versión sale de `CFBundleShortVersionString` en `SleepingFX/Info.plist`. El proyecto de Xcode
se regenera con `xcodegen generate` a partir de `project.yml`.

## Pruebas

Los self-tests no tocan el hardware de audio: usan búferes sintéticos con el motor real.

```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest
```
```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins
```
```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins --only=<nombre>
```

- `--selftest`: routing, motor de tiempo real, atajos y utilidades.
- `--plugins`: además, plugins de Apple (ganancia exacta y cadena de 3 ranuras).
- `--only=<nombre>`: además, los plugins instalados cuyo nombre contenga ese texto (instanciar,
  render, cambio de frecuencia, estado e interfaz).
- `--snapshot-ui=<carpeta>`: además, dibuja fuera de pantalla las ventanas de atajos y de
  bienvenida (`shortcuts.png`, `welcome.png`) con salidas genéricas. Escribe atajos de prueba,
  así que solo funciona en una copia con otro `CFBundleIdentifier`. Las capturas de `docs/img`
  salen de ahí, una por idioma y con el acento azul de macOS:
  ```bash
  "<copia>.app/Contents/MacOS/SleepingFX" --selftest --snapshot-ui=<carpeta> -AppleLanguages "(en)" -AppleAccentColor 4
  ```

## Depuración

- **Registro:** `~/Library/Logs/SleepingFX/SleepingFX.log` (menú → «Mostrar registro…»).
  Para más detalle:
  ```bash
  defaults write com.sleepingfx.SleepingFX DebugLogging -bool YES
  ```
- **Copia de prueba aislada:** con otro `CFBundleIdentifier` (por ejemplo
  `com.sleepingfx.SleepingFX.test`) la app usa sus propios ajustes, registro y estados, sin
  tocar la que tienes instalada.
- **Modo simulado:** `DebugDryRun` ejecuta toda la lógica sin crear la captura (no necesita
  permiso). Con `DebugFailStart` además cada arranque falla a propósito, para probar los
  reintentos.
- **Control remoto para pruebas:** con `DebugCommands` activado, `Tools/sleepingfxctl.swift`
  envía órdenes a la app en marcha:
  ```bash
  defaults write com.sleepingfx.SleepingFX DebugCommands -bool YES
  ```
  ```bash
  swiftc Tools/sleepingfxctl.swift -o build/sleepingfxctl
  ```
  - `sleepingfxctl status`
  - `sleepingfxctl select-slot:<n>:<clave|nombre>`, `sleepingfxctl clear-slot:<n>`
  - `sleepingfxctl bypass-slot:<n>:on|off`
  - `sleepingfxctl open-ui:<n>`, `sleepingfxctl rescan`
  - `sleepingfxctl action:<acción>` (como si se pulsara su atajo)
  - `sleepingfxctl toggle-device:<nombre>`, `sleepingfxctl quit`
  - `sleepingfxctl move-slot:<de>:<a>`
  - `sleepingfxctl save-preset:<nombre>`, `load-preset:<nombre>`, `delete-preset:<nombre>`,
    `chain-per-output:on|off`
  - `sleepingfxctl welcome`, `about`, `check-updates`
  - `sleepingfxctl simulate-clip:<pico entrada>:<pico salida>` (lineal; prueba el aviso de
    clipping sin subir el volumen)
  - `sleepingfxctl snapshot:<carpeta>` (PNG de las ventanas abiertas)

  Con `-b <bundle id>` las órdenes van a una copia de prueba (por defecto,
  `com.sleepingfx.SleepingFX`). La lista completa está en `Support/DebugCommands.swift`.
- **Versión fingida:** `defaults write <bundle id> DebugPretendVersion -string 0.9` hace que el
  aviso de versiones nuevas crea que la app es más antigua.
- **Arranque al iniciar sesión desde la terminal:**
  ```bash
  /Applications/SleepingFX.app/Contents/MacOS/SleepingFX --login-item=on|off|status
  ```
- `Tools/setrate.swift` consulta o cambia la frecuencia de muestreo de un dispositivo, y
  `Tools/make_icon.swift` genera el icono.

Para volver a los valores por defecto:

```bash
defaults delete com.sleepingfx.SleepingFX
```

## Estructura

| Carpeta | Contenido |
|---|---|
| `SleepingFX/App` | Punto de entrada y `AppModel`, el coordinador |
| `SleepingFX/Audio` | Captura, agregado, utilidades de Core Audio y el motor de tiempo real |
| `SleepingFX/Plugin` | Catálogo, carga y estado de los Audio Units, ventanas de plugin, presets |
| `SleepingFX/Support` | Ajustes, atajos, permisos, registro, login item, idiomas, enlaces, aviso de versiones y self-tests |
| `SleepingFX/Resources` | Icono y traducciones (`en.lproj`, `es.lproj`) |
| `SleepingFX/UI` | Menú, ventanas de atajos y de bienvenida, «Acerca de», diálogo de presets y aviso en pantalla |
| `Tools` | Herramientas de desarrollo |
