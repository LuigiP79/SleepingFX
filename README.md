# SleepingFX

App de barra de menús para macOS que pasa **todo el audio del sistema** por una cadena de
**hasta 3 plugins** Audio Unit (Kirchhoff-EQ, Pro-Q…) **solo cuando la salida por defecto
es un dispositivo de tu lista** (de inicio, la Audient iD14). Con cualquier otra salida no
toca nada.

No usa drivers virtuales: captura el audio con la API de Core Audio que Apple llama
*process taps* (macOS 14.2+).

## Requisitos

- macOS 14.2 o posterior (probado en macOS 27, Apple Silicon).
- Herramientas de línea de comandos de Xcode (`swiftc`, `clang`) para compilar.
- Los plugins AU de efectos que quieras usar (tipo `aufx` o `aumf`).

## Compilar e instalar

```bash
./build.sh release          # → build/release/SleepingFX.app (universal arm64 + x86_64)
cp -R build/release/SleepingFX.app /Applications/
open /Applications/SleepingFX.app
```

El inicio de sesión también se puede gestionar desde la terminal:
`/Applications/SleepingFX.app/Contents/MacOS/SleepingFX --login-item=on|off|status`.

`build.sh` compila directamente con `swiftc`/`clang`. No necesita `xcodebuild`, que en este
Mac pide `xcodebuild -runFirstLaunch` con contraseña de administrador. También hay un
proyecto de Xcode generado con XcodeGen (`project.yml`, que se regenera con
`xcodegen generate`).

La app se firma *ad hoc* (sin certificado de desarrollador). Cada vez que la recompiles,
macOS la considera una app distinta y **vuelve a pedir los permisos**. Si añades tu Apple ID
en Xcode y firmas con ese certificado, los permisos se conservan entre compilaciones.

## Primer arranque: permisos

La primera vez macOS pedirá:

1. **Grabación de audio del sistema** (obligatorio). Sin él no se puede capturar el audio.
   Mientras no lo concedas, SleepingFX no toca el audio. Si lo denegaste, actívalo en
   *Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema*,
   o desde el menú con «Conceder permiso de captura de audio…».
2. **Carpeta Documentos** (solo con plugins de FabFilter). Pro-Q busca sus presets en
   `~/Documents/FabFilter` al cargarse. Hasta que respondas a ese aviso, el plugin bloquea
   SleepingFX y el menú no responde. Solo ocurre la primera vez.

SleepingFX desactiva las entradas propias de la iD14 en su dispositivo interno, así que no
debería pedir el micrófono. El texto para ese permiso está en el Info.plist por si acaso.

## Uso (menú del icono de la barra)

| Elemento | Qué hace |
|---|---|
| Línea de estado | Salida actual y si se está procesando (o por qué no) |
| Procesamiento activado (⌘E) | Interruptor general |
| Cadena de plugins: 1, 2, 3 | Cada ranura tiene su submenú: «Abrir interfaz…», «Bypass», «Vacía» y los efectos instalados por fabricante. Se procesan en orden 1 → 2 → 3 y las vacías se saltan |
| Bypass de toda la cadena | Deja pasar el audio sin procesar, sin descargar los plugins |
| Latencia | Suma de los plugins activos y latencia total aproximada del camino |
| Reescanear y recargar plugins | Vuelve a leer los plugins instalados y recarga los de la cadena conservando sus ajustes. Úsalo tras instalar uno nuevo o si alguno se queda mal |
| Dispositivos procesados | Marca o desmarca salidas. Las desconectadas se pueden quitar |
| Tamaño de buffer | De 128 a 2048 muestras (por defecto 512) |
| Atajos de teclado… | Ventana para asignar atajos globales a las acciones (ver abajo) |
| Abrir al iniciar sesión | Login item mediante `SMAppService` (mejor con la app en /Applications) |
| Mostrar registro… | Abre `~/Library/Logs/SleepingFX/SleepingFX.log` |

El icono cambia según el estado: procesando, inactivo, esperando permiso o error.

### Atajos de teclado globales

En «Atajos de teclado…» puedes asignar una combinación a cada acción:

- activar o desactivar el procesamiento;
- bypass de toda la cadena;
- bypass de cada plugin (1, 2 y 3);
- mostrar u ocultar la interfaz de cada plugin;
- reescanear y recargar plugins.

Haz clic en el botón de la acción y pulsa la combinación. Esc cancela y ⌫ borra el atajo.

- **Funcionan en todo el sistema**, aunque SleepingFX no esté en primer plano. Usan
  `RegisterEventHotKey`, que no necesita permiso de Accesibilidad.
- **Combinaciones válidas:** tienen que llevar ⌘ o ⌃, o ser una tecla F sola. macOS 15+ no
  acepta atajos globales solo con ⌥ o ⌥⇧, y una tecla sin modificadores te impediría
  escribirla en otras apps.
- **Combinación repetida:** si asignas una que ya tenía otra acción, pasa a la nueva.
- **Combinación ocupada:** si otra app ya la usa, la ventana lo indica.
- **Aviso en pantalla:** al usar un atajo aparece un aviso breve, por ejemplo
  «Pro-Q 3: en bypass». Se puede desactivar en la misma ventana.

## Cómo funciona

```
apps ──► iD14 (stream de salida) ──► [captura, mutedWhenTapped]
                                          │
          agregado privado (reloj de la iD14, captura con drift compensation)
                                          │
                       IOProc (hilo de tiempo real, C/ObjC)
                 captura → AU (estéreo) → salida de la iD14
```

- **Captura** (`CaptureSession.swift`). Se crea un `CATapDescription` del stream de salida de la
  iD14 que excluye el propio proceso de SleepingFX, con `muteBehavior = .mutedWhenTapped`: el audio
  original se silencia y solo suena el procesado. Si ese tipo de captura falla, se usa una
  captura global estéreo como alternativa.
- **Agregado privado.** Combina la iD14 (dispositivo principal y reloj) con la captura. Las
  entradas propias de la iD14 se desactivan con `kAudioDevicePropertyIOProcStreamUsage`. El
  mapeo de canales se calcula con una función pura, `CaptureSession.makeRouting`, que tiene tests.
- **IOProc** (`SFXIOEngine.m`). No usa locks ni reserva memoria. Copia en seco los canales
  que no procesa y desentrelaza el par estéreo preferido de la salida. Llama al
  `AURenderBlock` del plugin en trozos de hasta 4096 muestras. Además:
  - sustituye NaN o Inf por silencio;
  - si el render falla, deja pasar el audio sin procesar;
  - el plugin se cambia en caliente con un intercambio atómico.
- **Cadena** (`SFXIOEngine.m`). Tiene 3 ranuras en serie, cada una con su puntero atómico y
  su bypass. Cada plugin lee el resultado del anterior y escribe en otro búfer (alternando
  entre dos). Las ranuras vacías o en bypass se saltan, y los NaN/Inf se limpian tras cada
  plugin para que uno defectuoso no estropee al siguiente. Cambiar el plugin de una ranura
  no interrumpe las otras.
- **Plugin** (`PluginHost.swift`). Usa `AUAudioUnit.instantiate` en el hilo principal (los
  plugins JUCE lo necesitan) con formato estéreo Float32 no entrelazado. La interfaz sale de
  `requestViewController`, con una ventana por ranura. El estado (`fullState`) se guarda en
  `~/Library/Application Support/SleepingFX/PluginStates/`:
  - `slot<N>-<tipo-subtipo-fabricante>.plist` para cada ranura;
  - `<tipo-subtipo-fabricante>.plist` con el último estado de ese plugin, que se usa al
    ponerlo en una ranura nueva.

  Se guarda al cambiar de plugin, al cerrar su ventana, cada 30 s si ha cambiado y al salir,
  y se restaura al arrancar.
- **Por dispositivo** (`AppModel.swift`). Escucha la salida por defecto y, en el dispositivo,
  la frecuencia de muestreo, la configuración de streams, el par estéreo preferido y si sigue
  vivo. Los cambios se agrupan (0,3 s) y se aplican en serie:
  - si la salida está en la lista, se monta la sesión; si no, se desmonta y el audio queda
    intacto;
  - un cambio de frecuencia reconstruye la sesión y vuelve a preparar el plugin a la nueva
    frecuencia.
- **Robustez**
  - Las llamadas a Core Audio van fuera del hilo principal y tienen tiempo límite, así que la
    interfaz no se cuelga.
  - Si falla el montaje, se reintenta a los 1, 2, 4, 8 y 16 s.
  - Un *watchdog* detecta si el IOProc deja de avanzar o si cambia el layout, y reconstruye
    la sesión (como mucho 5 veces cada 2 min).
  - La sesión se desmonta al dormir y se vuelve a montar al despertar.
  - Si la app se cierra mal dos veces seguidas, el siguiente arranque no carga el plugin
    automáticamente, por si el plugin era la causa.
  - Si SleepingFX se cierra o se cuelga, macOS destruye la captura y el agregado (son del proceso) y
    el audio vuelve a la normalidad.

**Latencia total aproximada** = 2 × buffer + latencia de salida de la iD14 + latencia del
plugin. Con 512 muestras a 48 kHz son algo más de 21 ms más el plugin.

## Limitaciones conocidas

- Solo se procesa el par estéreo preferido de la salida (normalmente 1-2). El resto de
  canales pasa sin procesar.
- El orden de la cadena es el de las ranuras. Para reordenar, cambia los plugins de ranura;
  cada ranura guarda sus propios ajustes.
- Para que el login item funcione bien, la app debe estar en /Applications.
- Con firma *ad hoc*, cada recompilación vuelve a pedir los permisos (ver arriba).
- Algunos plugins (FabFilter) piden acceso a Documentos la primera vez que se abren.

## Depuración y pruebas

- **Self-tests** (no tocan el hardware de audio):
  ```bash
  build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest            # motor, routing, utilidades
  build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins  # + plugins instalados reales
  ```
- **Registro detallado:** `defaults write com.sleepingfx.SleepingFX DebugLogging -bool YES`
- **Control remoto para pruebas:** primero
  `defaults write com.sleepingfx.SleepingFX DebugCommands -bool YES`. Después se compila la herramienta
  con `swiftc Tools/sleepingfxctl.swift -o build/sleepingfxctl` y se usa así:
  - `sleepingfxctl status`
  - `sleepingfxctl select-slot:<n>:<clave|nombre>`, `sleepingfxctl clear-slot:<n>`
  - `sleepingfxctl bypass-slot:<n>:on|off`
  - `sleepingfxctl open-ui:<n>`, `sleepingfxctl rescan`
  - `sleepingfxctl action:<acción>`, que ejecuta una acción como si se pulsara su atajo
  - `sleepingfxctl toggle-device:<nombre>`, `sleepingfxctl quit`

  La lista completa está en `DebugCommands.swift`.
- **Copia de prueba aislada:** con otro `CFBundleIdentifier` (por ejemplo
  `com.sleepingfx.SleepingFX.test`) la app usa sus propios ajustes, registro y estados. Así se puede
  probar sin tocar la SleepingFX que estás usando.
- **Modo simulado:** `defaults write com.sleepingfx.SleepingFX DebugDryRun -bool YES` ejecuta toda la
  lógica sin crear la captura. Si además pones `DebugFailStart`, cada arranque falla a propósito,
  para probar los reintentos.
- `Tools/setrate.swift` consulta o cambia la frecuencia de muestreo de un dispositivo, y
  `Tools/make_icon.swift` genera el icono.

Para volver a los valores por defecto: `defaults delete com.sleepingfx.SleepingFX`.
