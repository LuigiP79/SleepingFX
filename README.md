# SleepingFX

[![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-blue)](#requisitos)
[![Apple Silicon e Intel](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-lightgrey)](#requisitos)
[![Licencia MIT](https://img.shields.io/badge/licencia-MIT-green)](LICENSE)
[![Descargar](https://img.shields.io/github/v/release/LuigiP79/SleepingFX?label=descargar)](https://github.com/LuigiP79/SleepingFX/releases/latest)

App de barra de menús para macOS que pasa **todo el audio del sistema** por una cadena de
**hasta 3 plugins Audio Unit** (un EQ, un compresor, una corrección de sala…), **solo cuando la
salida de audio es una de las que tú eliges**. Con cualquier otra salida no toca nada.

No instala drivers ni dispositivos virtuales: usa la captura de audio del sistema que macOS
incluye desde Sonoma 14.2.

> **English:** SleepingFX is a macOS menu-bar app that runs all system audio through a chain of
> up to three Audio Unit effects, only while the default output is a device you picked. No
> virtual driver needed (it uses Core Audio process taps, macOS 14.2+). The app is in Spanish.

## Qué hace

- **Cadena de 3 plugins** Audio Unit (`aufx` y `aumf`), en serie, con bypass por plugin y de
  toda la cadena. Puedes cambiar un plugin mientras suena sin cortar el audio.
- **Solo en las salidas que elijas.** Por ejemplo, tu interfaz de audio o tus monitores sí, y
  los altavoces del portátil o los auriculares Bluetooth no.
- **La interfaz de cada plugin** en su propia ventana. Los ajustes se guardan y se recuperan al
  volver a abrir la app.
- **Atajos de teclado globales** para activar, hacer bypass o abrir cada plugin, con un aviso en
  pantalla.
- **Aguanta los cambios:** conectar y desconectar la interfaz, cambiar la frecuencia de
  muestreo o dormir el Mac. Si algo falla, el audio vuelve a sonar sin procesar.
- Puede **abrirse al iniciar sesión** y vive solo en la barra de menús, sin icono en el Dock.

## Requisitos

| | |
|---|---|
| **macOS** | **14.2 Sonoma o posterior** (Sonoma 14.2+, Sequoia 15 y versiones siguientes). En versiones anteriores la app no se abre, porque la captura de audio del sistema no existe. |
| **Mac** | Apple Silicon o Intel (la app es universal). Desarrollada y probada en macOS 27 con Apple Silicon. En Intel compila, pero no se ha probado. |
| **Plugins** | Cualquier efecto Audio Unit instalado: los de `/Library/Audio/Plug-Ins/Components` o `~/Library/Audio/Plug-Ins/Components`, los AUv3 de apps y los que trae macOS (AUNBandEQ, AUDelay…). Los VST/VST3 no. |
| **Salida** | Cualquier salida de audio de macOS (probada con interfaces USB). Se procesa su par estéreo principal. |

## Instalación

1. Descarga el `.dmg` de la [última versión](https://github.com/LuigiP79/SleepingFX/releases/latest).
2. Ábrelo y arrastra **SleepingFX** a la carpeta **Aplicaciones**.
3. **La primera vez hay que autorizarla**, porque la app no está firmada con un certificado de
   Apple de pago. Ábrela desde Aplicaciones; macOS dirá que no puede comprobarla. Cierra
   ese aviso, ve a **Ajustes del Sistema → Privacidad y seguridad** y, abajo del todo, pulsa
   **«Abrir igualmente»** junto al aviso de SleepingFX. Confirma con tu contraseña o Touch ID.

   Si prefieres la terminal, esto hace lo mismo:
   ```bash
   xattr -dr com.apple.quarantine /Applications/SleepingFX.app
   ```

Solo hace falta la primera vez. Al instalar una versión nueva se repite este paso y macOS
vuelve a pedir el permiso de audio.

## Tutorial: de cero a escuchar con tus plugins

### 1. Abre SleepingFX

Aparece un icono de onda (〰) en la barra de menús, arriba a la derecha. No sale ventana ni
icono en el Dock: todo se hace desde ese menú.

En el primer arranque no se procesa nada. La primera línea del menú dice
**«Elige una salida en «Dispositivos procesados»»**.

### 2. Elige qué salidas procesar

1. Abre el menú → **Dispositivos procesados**.
2. Marca la salida donde quieres los efectos, por ejemplo tu interfaz de audio. La que está
   sonando ahora lleva al lado «(salida actual)».

Puedes marcar varias. Cuando la salida de macOS (Ajustes del Sistema → Sonido → Salida) es
una de las marcadas, SleepingFX procesa; si cambias a otra, deja el audio tal cual. Las salidas
marcadas que desconectes siguen en la lista para cuando vuelvas a conectarlas.

### 3. Da el permiso de audio

En cuanto la salida actual está en la lista, macOS pide permiso para **grabar el audio del
sistema**. Acéptalo: es lo que permite a SleepingFX recoger el sonido de las apps, procesarlo y
enviarlo a la salida. El audio no se graba ni sale del Mac.

Si lo denegaste, el menú muestra **«Conceder permiso de captura de audio…»**. También se
activa en *Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del
sistema*.

Cuando todo va bien, el menú dice **«Procesando: <tu salida>»** y el icono pasa a ser un
círculo con la onda. Sin plugins, el audio pasa limpio.

### 4. Añade plugins a la cadena

En la sección **Cadena de plugins** hay tres ranuras: **1 · Vacía**, **2 · Vacía** y
**3 · Vacía**.

1. Abre la ranura **1** y elige un plugin. Están agrupados por fabricante.
2. Se carga en uno o dos segundos y empieza a sonar. La ranura pasa a llamarse con el nombre
   del plugin.
3. Si quieres más, repite en las ranuras 2 y 3. El audio pasa en orden 1 → 2 → 3 y las ranuras
   vacías se saltan.

Para quitar un plugin, elige **«Vacía (sin plugin)»** en su ranura.

### 5. Ajusta cada plugin

En el submenú de la ranura, **«Abrir interfaz…»** abre la ventana del plugin. Los cambios se
oyen al momento y se guardan solos: al cerrar la ventana, cada 30 segundos si ha cambiado algo
y al salir de la app. Cada ranura guarda sus propios ajustes. Si pones en una ranura un plugin
que ya usaste, empieza con sus últimos ajustes.

### 6. Compara con y sin efectos

- **Bypass** en el submenú de una ranura salta solo ese plugin.
- **Bypass de toda la cadena** deja pasar el audio limpio sin descargar los plugins.
- **Procesamiento activado** (⌘E con el menú abierto) apaga SleepingFX del todo: el audio
  vuelve al camino normal de macOS.

### 7. Asigna atajos de teclado

Menú → **Atajos de teclado…**. Haz clic en **Grabar atajo** junto a una acción y pulsa la
combinación. Esc cancela y ⌫ borra el atajo.

![Ventana de atajos de teclado](docs/img/atajos.png)

- Funcionan **en todo el sistema**, aunque estés en otra app, y no necesitan permiso de
  Accesibilidad.
- Tienen que llevar **⌘ o ⌃**, o ser una **tecla F sola** (F13…F19 son buena opción). macOS
  no acepta atajos globales solo con ⌥.
- Si eliges una combinación que ya tenía otra acción, pasa a la nueva. Si la usa otra app, la
  ventana avisa.
- Al usar un atajo aparece un aviso breve, por ejemplo «Bypass de toda la cadena:
  activado». Se puede apagar en la misma ventana.

### 8. Que arranque sola

Marca **«Abrir al iniciar sesión»** en el menú. Si macOS pide aprobarlo, aparece
**«Aprobar en Ajustes del Sistema…»**. Funciona mejor con la app en Aplicaciones.

### 9. Ajusta la latencia (opcional)

**Tamaño de buffer** va de 128 a 2048 muestras; por defecto, 512. Menos muestras dan menos
retraso pero más carga, y con plugins pesados puede haber cortes. La línea de latencia del menú
muestra lo que añaden los plugins y el total aproximado. Con 512 muestras a 48 kHz son algo más
de 21 ms más lo que añadan los plugins: no se nota con música ni con vídeo.

## Referencia del menú

| Elemento | Qué hace |
|---|---|
| Línea de estado | Qué está pasando: «Procesando: …», «Sin procesar: …», «Desactivado», errores |
| Procesamiento activado (⌘E) | Interruptor general |
| Cadena de plugins · 1, 2, 3 | Cada ranura: «Abrir interfaz…», «Bypass», latencia, «Vacía (sin plugin)» y los efectos por fabricante |
| Bypass de toda la cadena | Audio limpio sin descargar los plugins |
| Reescanear y recargar plugins | Vuelve a buscar los plugins instalados y recarga la cadena conservando los ajustes. Úsalo tras instalar uno nuevo o si alguno se queda colgado |
| Dispositivos procesados | Las salidas en las que actúa SleepingFX |
| Tamaño de buffer | 128 a 2048 muestras |
| Atajos de teclado… | Atajos globales para cada acción |
| Abrir al iniciar sesión | Arranque automático |
| Mostrar registro… | Abre el registro en el Finder (útil si algo falla) |
| Salir de SleepingFX (⌘Q) | Cierra la app; el audio vuelve a la normalidad al instante |

Icono de la barra: onda sola (no procesa), onda en círculo (procesa sin plugins activos), círculo
relleno (procesa con plugins) y triángulo de aviso (falta el permiso o hay un error).

## Problemas frecuentes

**No suena nada al activar SleepingFX.** Mira la primera línea del menú. Si dice «Falta el
permiso de captura de audio», concédelo (paso 3). Si no, prueba **Salir** y volver a abrir: al
salir, el audio vuelve siempre al camino normal.

**El menú no responde justo después de elegir un plugin.** Algunos plugins piden acceso a la
carpeta Documentos la primera vez (los de FabFilter, por ejemplo). Busca ese aviso de macOS,
que puede quedar detrás de otras ventanas, y respóndelo.

**Un plugin no aparece.** Usa **Reescanear y recargar plugins**. Solo se listan efectos Audio
Unit; los instrumentos y los VST no.

**Se oye con cortes o chasquidos.** Sube el **Tamaño de buffer** (1024) o quita algún plugin
pesado.

**Tras actualizar, vuelve a pedir el permiso.** Es normal: macOS trata cada versión como una
app nueva, porque no está firmada con un certificado de Apple de pago.

**Solo se procesan los canales 1-2.** SleepingFX procesa el par estéreo principal de la salida
(*Configuración de Audio MIDI → Configurar altavoces*). El resto de canales pasa sin tocar.

**Si la app se cierra de golpe dos veces seguidas**, el siguiente arranque no carga los
plugins, por si alguno era la causa. Elígelos de nuevo o usa **Reescanear y recargar plugins**.

Si nada de esto lo resuelve, abre un [issue](https://github.com/LuigiP79/SleepingFX/issues) con
tu versión de macOS, la salida, los plugins y el registro (**Mostrar registro…**).

## Desinstalar

1. En el menú, desmarca **Abrir al iniciar sesión** y pulsa **Salir de SleepingFX**.
2. Retira el permiso de audio y lleva la app a la Papelera:
   ```bash
   tccutil reset All com.sleepingfx.SleepingFX
   ```
   ```bash
   mv /Applications/SleepingFX.app ~/.Trash/
   ```
3. Si quieres borrar también los ajustes y los estados de los plugins:
   ```bash
   defaults delete com.sleepingfx.SleepingFX
   ```
   ```bash
   mv ~/Library/Application\ Support/SleepingFX ~/Library/Logs/SleepingFX ~/.Trash/
   ```

## Compilar desde el código

Basta con las *Command Line Tools* de Xcode (`xcode-select --install`); no hace falta Xcode
completo.

```bash
git clone https://github.com/LuigiP79/SleepingFX.git
```
```bash
cd SleepingFX && ./build.sh release
```

Eso deja `build/release/SleepingFX.app` (universal, firmada *ad hoc*). Para el instalador:

```bash
./make_dmg.sh
```

El DMG queda en `build/SleepingFX-<versión>.dmg`. Hay también un proyecto de Xcode generado
con [XcodeGen](https://github.com/yonaskolb/XcodeGen) a partir de `project.yml`.

Para comprobar que todo funciona sin tocar el hardware de audio:

```bash
build/release/SleepingFX.app/Contents/MacOS/SleepingFX --selftest --plugins
```

Cómo funciona por dentro, las opciones de depuración y las herramientas de prueba están en
[docs/ARQUITECTURA.md](docs/ARQUITECTURA.md).

## Licencia

[MIT](LICENSE). Audio Unit, Core Audio y macOS son marcas de Apple Inc. Los plugins de terceros
tienen sus propias licencias.
