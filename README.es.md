# SleepingFX

[English](README.md) · **Español**

[![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-blue)](#requisitos)
[![Apple Silicon e Intel](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-lightgrey)](#requisitos)
[![Licencia MIT](https://img.shields.io/badge/licencia-MIT-green)](LICENSE)
[![Descargar](https://img.shields.io/github/v/release/LuigiP79/SleepingFX?label=descargar)](https://github.com/LuigiP79/SleepingFX/releases/latest)

App de barra de menús para macOS que pasa **todo el audio del sistema** por una cadena de
**hasta 3 plugins Audio Unit** (un EQ, un compresor, una corrección de sala…), **solo cuando la
salida de audio es una de las que tú eliges**. Con cualquier otra salida no toca nada.

No instala drivers ni dispositivos virtuales: usa la captura de audio del sistema que macOS
incluye desde Sonoma 14.2.

<p align="center"><img src="docs/img/welcome-es.png" width="480" alt="Ventana de bienvenida de SleepingFX"></p>

## Qué hace

- **Cadena de 3 plugins** Audio Unit (`aufx` y `aumf`), en serie, con bypass por plugin y de
  toda la cadena. Puedes cambiar un plugin mientras suena: el audio sigue,
  sin efectos durante un segundo más o menos.
- **Solo en las salidas que elijas.** Por ejemplo, tu interfaz de audio o tus monitores sí, y
  los altavoces del portátil o los auriculares Bluetooth no.
- **La interfaz de cada plugin** en su propia ventana. Los ajustes se guardan y se recuperan al
  volver a abrir la app.
- **Reordenar la cadena:** mueve un plugin a otra ranura con sus ajustes, o intercambia dos.
- **Presets:** guarda la cadena entera (plugins, bypass y todos sus ajustes) con un nombre y
  recupérala con un clic.
- **Una cadena distinta para cada salida,** si quieres: la corrección de sala en los monitores y
  otra cosa en los auriculares, y se cambia sola.
- **Aviso de clipping, y nada más.** El icono de la barra de menús avisa cuando la salida pasa
  de 0 dBFS, y el menú dice si lo han subido tus plugins o el sonido ya llegaba así.
  SleepingFX nunca cambia el sonido por su cuenta: no hay ningún limitador escondido.
- **Atajos de teclado globales** para activar, hacer bypass o abrir cada plugin, con un aviso en
  pantalla.
- **Aguanta los cambios:** conectar y desconectar la interfaz, cambiar la frecuencia de
  muestreo o dormir el Mac. Si algo falla, el audio vuelve a sonar sin procesar.
- Puede **abrirse al iniciar sesión** y vive solo en la barra de menús, sin icono en el Dock.
- **En español y en inglés:** sigue el idioma del Mac (con cualquier otro idioma, inglés). Para
  cambiarlo solo en SleepingFX: *Ajustes del Sistema → General → Idioma y región →
  Aplicaciones*.
- **Aviso de versiones nuevas:** una vez al día mira en GitHub si hay una versión nueva. Se puede
  desactivar.

## Requisitos

| | |
|---|---|
| **macOS** | **14.2 Sonoma o posterior** (Sonoma 14.2+, Sequoia 15 y versiones siguientes). En versiones anteriores la app no se abre, porque la captura de audio del sistema no existe. |
| **Mac** | Apple Silicon o Intel (la app es universal). Desarrollada y probada en macOS 27 con Apple Silicon. En Intel compila, pero no se ha probado. |
| **Plugins** | Cualquier efecto Audio Unit instalado: los de `/Library/Audio/Plug-Ins/Components` o `~/Library/Audio/Plug-Ins/Components`, los AUv3 de apps y los que trae macOS (AUNBandEQ, AUDelay…). Los VST/VST3 no. |
| **Salida** | Cualquier salida de audio de macOS (probada con interfaces USB). Se procesa su par estéreo principal. |

## Instalación

1. Descarga el `.dmg` de la [última versión](https://github.com/LuigiP79/SleepingFX/releases/latest).
2. Ábrelo y arrastra **SleepingFX** a la carpeta **Aplicaciones** (en el DMG se llama
   «Applications»).
3. **La primera vez hay que autorizarla**, porque la app no está firmada con un certificado de
   Apple de pago. Ábrela desde Aplicaciones; macOS dirá que no puede comprobarla. Cierra
   ese aviso, ve a **Ajustes del Sistema → Privacidad y seguridad** y, abajo del todo, pulsa
   **«Abrir igualmente»** junto al aviso de SleepingFX. Confirma con tu contraseña o Touch ID.

   Si prefieres la terminal, esto hace lo mismo:
   ```bash
   xattr -dr com.apple.quarantine /Applications/SleepingFX.app
   ```

Solo hace falta una vez por versión. Al instalar una versión nueva se repite este paso y macOS
vuelve a pedir el permiso de audio.

## Tutorial: de cero a escuchar con tus plugins

### 1. Abre SleepingFX

Aparece un icono de onda en la barra de menús, arriba a la derecha. No hay icono en el Dock:
todo se hace desde ese menú.

La primera vez se abre una **ventana de bienvenida** con las tres cosas que necesita SleepingFX:
qué salidas procesar, el permiso de audio y el primer plugin. Los pasos 2 a 4 explican lo mismo
desde el menú. Puedes volver a abrirla en **Ayuda ▸ Guía de bienvenida…**.

No se procesa nada hasta que eliges una salida. Mientras tanto, la primera línea del menú dice
**«Elige una salida en «Dispositivos procesados»»**.

### 2. Elige qué salidas procesar

1. Abre el menú → **Dispositivos procesados**.
2. Marca la salida donde quieres los efectos, por ejemplo tu interfaz de audio. La que está
   sonando ahora lleva al lado «(salida actual)».

Puedes marcar varias. Cuando la salida de macOS (Ajustes del Sistema → Sonido → Salida) es
una de las marcadas, SleepingFX procesa; si cambias a otra, deja el audio tal cual. Las salidas
marcadas que desconectes siguen en la lista para cuando vuelvas a conectarlas.

### 3. Da el permiso de audio

En cuanto la salida actual está en la lista (o al pulsar **Permitir…** en la ventana de
bienvenida), macOS pide permiso para **grabar el audio del sistema**. Acéptalo: es lo que
permite a SleepingFX recoger el sonido de las apps, procesarlo y enviarlo a la salida. El sonido
nunca se guarda ni se envía a ningún sitio.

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
   del plugin y se abre su interfaz.
3. Si quieres más, repite en las ranuras 2 y 3. El audio pasa en orden 1 → 2 → 3 y las ranuras
   vacías se saltan.

Para quitar un plugin, elige **«Vacía (sin plugin)»** en su ranura.

### 5. Ajusta cada plugin

En el submenú de la ranura, **«Abrir interfaz…»** abre la ventana del plugin. Los cambios se
oyen al momento y se guardan solos: al cerrar la ventana, cada 30 segundos si ha cambiado algo
y al salir de la app. Cada ranura guarda sus propios ajustes. Si pones en una ranura un plugin
que ya usaste, empieza con sus últimos ajustes.

### 6. Cambia el orden

En el submenú de una ranura, **«Mover a ▸»** lleva el plugin a otra ranura con sus ajustes y su
bypass. Si esa ranura ya tiene un plugin, se intercambian. El audio sigue sonando.

### 7. Guarda presets

**Presets ▸ Guardar la cadena actual como preset…** pide un nombre y guarda la cadena entera:
qué plugin hay en cada ranura, cuáles están en bypass y todos sus ajustes. Elige un preset en el
mismo menú para cargarlo; sustituye a la cadena actual. **Eliminar preset ▸** lo manda a la
Papelera, así que aún puedes recuperarlo.

### 8. Una cadena para cada salida (opcional)

Con **Presets ▸ Una cadena distinta para cada salida** marcado, cada salida procesada recuerda
su propia cadena. Cuando macOS cambia de salida, SleepingFX guarda la cadena de la que dejas y
carga la de la salida a la que llegas. Una salida que aún no tiene cadena se queda con la actual
y, desde entonces, es la suya.

### 9. Compara con y sin efectos

- **Bypass** en el submenú de una ranura salta solo ese plugin.
- **Bypass de toda la cadena** deja pasar el audio limpio sin descargar los plugins.
- **Procesamiento activado** (⌘E con el menú abierto) apaga SleepingFX del todo: el audio
  vuelve al camino normal de macOS.

### 10. Vigila el nivel

Dentro de SleepingFX el audio va en coma flotante de 32 bits, así que nunca clipea entre un
plugin y el siguiente. Lo que clipea es el final del camino: el conversor de la salida no pasa de
0 dBFS y lo que sobre se corta.

Por eso SleepingFX vigila el nivel que sale de la cadena. Si pasa de 0 dBFS, el icono de la
barra de menús se convierte unos segundos en una onda con un signo de exclamación, y el menú
dice cuándo pasó y cuánto subió el pico. Por ejemplo: «Por encima de 0 dBFS a las 21:14:05
(pico +1.8 dB), lo suben los plugins». En ese caso, baja la ganancia de salida del último plugin
o el realce que diste con el EQ. Si dice «ya venía así en el sonido original», el sonido llegó a
SleepingFX ya por encima de 0 dBFS: lo que va fuerte es el origen, no tu cadena.

SleepingFX no lo corrige por ti: no hay limitador, y el sonido es exactamente el que hacen tus
plugins. Si no quieres que cambie el icono, desmarca **Avisar del clipping en el icono de la
barra de menús**; la línea del menú se mantiene.

### 11. Asigna atajos de teclado

Menú → **Atajos de teclado…**. Haz clic en **Grabar atajo** junto a una acción y pulsa la
combinación. Esc cancela y ⌫ borra el atajo.

<p align="center"><img src="docs/img/shortcuts-es.png" width="480" alt="Ventana de atajos de teclado"></p>

- Funcionan **en todo el sistema**, aunque estés en otra app, y no necesitan permiso de
  Accesibilidad.
- Tienen que llevar **⌘ o ⌃**, o ser una **tecla F sola** (F13…F19 son buena opción). macOS
  no acepta atajos globales solo con ⌥.
- Si eliges una combinación que ya tenía otra acción, pasa a la nueva. Si la usa otra app, la
  ventana avisa.
- Al usar un atajo aparece un aviso breve, por ejemplo «Bypass de toda la cadena:
  activado». Se puede apagar en la misma ventana.

### 12. Que arranque sola

Marca **«Abrir al iniciar sesión»** en el menú. Si macOS pide aprobarlo, aparece
**«Aprobar en Ajustes del Sistema…»**. Funciona mejor con la app en Aplicaciones.

### 13. Ajusta la latencia (opcional)

**Tamaño de buffer** va de 128 a 2048 muestras; por defecto, 512. Menos muestras dan menos
retraso pero más carga, y con plugins pesados puede haber cortes. La línea de latencia del menú
muestra lo que añaden los plugins y el total aproximado. Con 512 muestras a 48 kHz son algo más
de 21 ms más lo que añadan los plugins: no se nota con música ni con vídeo.

## Referencia del menú

| Elemento | Qué hace |
|---|---|
| Actualización disponible: SleepingFX x.y.z… | Solo si hay una versión nueva. Abre su página de descarga |
| Línea de estado | Qué está pasando: «Procesando: …», «Sin procesar: …», «Desactivado», errores |
| Por encima de 0 dBFS a las … | Solo después de que la salida pase de 0 dBFS: cuándo, cuánto y si lo hicieron los plugins |
| Procesamiento activado (⌘E) | Interruptor general |
| Cadena de plugins · 1, 2, 3 | Cada ranura: «Abrir interfaz…», «Bypass», latencia, «Mover a ▸», «Vacía (sin plugin)» y los efectos por fabricante |
| Presets | Cargar, guardar y eliminar presets, y «Una cadena distinta para cada salida» |
| Bypass de toda la cadena | Audio limpio sin descargar los plugins |
| Reescanear y recargar plugins | Vuelve a buscar los plugins instalados y recarga la cadena conservando los ajustes. Úsalo tras instalar uno nuevo o si alguno se queda colgado |
| Dispositivos procesados | Las salidas en las que actúa SleepingFX |
| Tamaño de buffer | 128 a 2048 muestras |
| Avisar del clipping en el icono de la barra de menús | Si el icono cambia cuando la salida pasa de 0 dBFS |
| Atajos de teclado… | Atajos globales para cada acción |
| Abrir al iniciar sesión | Arranque automático |
| Ayuda ▸ | Guía de bienvenida…, Tutorial en línea, Informar de un problema…, Mostrar registro…, Buscar actualizaciones…, Buscar actualizaciones automáticamente |
| Acerca de SleepingFX | Versión, licencia y enlaces |
| Salir de SleepingFX (⌘Q) | Cierra la app; el audio vuelve a la normalidad al instante |

Icono de la barra: onda sola (no procesa), onda en círculo (procesa sin plugins activos), círculo
relleno (procesa con plugins), onda con exclamación (la salida acaba de pasar de 0 dBFS) y
triángulo de aviso (falta el permiso o hay un error).

## Privacidad

- **El sonido no sale de tu Mac.** Se procesa en memoria y nunca se guarda ni se envía.
- **La única conexión a internet** es el aviso de versiones nuevas: una vez al día, si está
  activado, SleepingFX pregunta a `api.github.com` por la última versión de este repositorio. La
  consulta no lleva más datos que la versión de la app. Se desactiva en **Ayuda ▸ Buscar
  actualizaciones automáticamente**; **Buscar actualizaciones…**, en el mismo menú, solo mira
  cuando tú lo pides.
- **Qué guarda:** sus ajustes (`com.sleepingfx.SleepingFX`), los ajustes de los plugins, los
  presets y las cadenas por salida en `~/Library/Application Support/SleepingFX`, y un registro
  en `~/Library/Logs/SleepingFX`.

## Actualizar

Cuando sale una versión nueva, la primera línea del menú dice **«Actualización disponible:
SleepingFX x.y.z…»**. Abre la página de esa versión: descarga el `.dmg` y sustituye la app en
Aplicaciones. Se conservan los ajustes, los de los plugins y los presets. Como en la primera
instalación, macOS pide autorizar la versión nueva y volver a dar el permiso de audio.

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

**El icono muestra una exclamación.** La salida ha pasado de 0 dBFS: mira el paso 10.

**Tras actualizar, vuelve a pedir el permiso.** Es normal: macOS trata cada versión como una
app nueva, porque no está firmada con un certificado de Apple de pago.

**Solo se procesan los canales 1-2.** SleepingFX procesa el par estéreo principal de la salida
(*Configuración de Audio MIDI → Configurar altavoces*). El resto de canales pasa sin tocar.

**Si la app se cierra de golpe dos veces seguidas**, el siguiente arranque no carga los
plugins, por si alguno era la causa. Elígelos de nuevo o usa **Reescanear y recargar plugins**.

Si nada de esto lo resuelve, abre un [issue](https://github.com/LuigiP79/SleepingFX/issues/new/choose)
(también desde **Ayuda ▸ Informar de un problema…**) con tu versión de macOS, la salida, los
plugins y el registro (**Ayuda ▸ Mostrar registro…**). Se puede escribir en español.

## Desinstalar

1. En el menú, desmarca **Abrir al iniciar sesión** y pulsa **Salir de SleepingFX**.
2. Retira el permiso de audio y lleva la app a la Papelera:
   ```bash
   tccutil reset All com.sleepingfx.SleepingFX
   ```
   ```bash
   mv /Applications/SleepingFX.app ~/.Trash/
   ```
3. Si quieres borrar también los ajustes, los de los plugins y los presets:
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
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) (en inglés).

## Licencia

[MIT](LICENSE). Audio Unit, Core Audio y macOS son marcas de Apple Inc. Los plugins de terceros
tienen sus propias licencias.
