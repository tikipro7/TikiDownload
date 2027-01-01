# TikiDownload 2.5.11 — lo bueno de Gimme, sin tocar velocidad

Base: tu 2.5.10 (`TikiDownload_mejor.zip`), trabajada en copia aparte.
**No se cambió velocidad, hilos, segmentos, cookies ni reanudar/recuperación.**
Ningún camino nuevo borra segmentos ni pone progreso en 0. Los chequeos
nuevos solo corren antes de encolar o antes del primer byte de una descarga
nueva (sin avance y sin segmentos guardados): una descarga viva no se toca.

## Qué se agregó

1. **Espacio libre antes de encolar**
   - Si ya no cabe ni la reserva de 512 MiB, no se encola y avisa en español
     cuánto queda libre.
   - Cuando el servidor informa el tamaño (antes de bajar el primer byte),
     si el archivo + lo que falta de otras descargas conocidas no cabe con
     la reserva, queda pausada con mensaje claro. No se bajó ni se borró nada;
     libera espacio y reanuda.

2. **Detector de duplicados**
   - Al agregar: misma URL o mismo nombre que una descarga conocida →
     alerta **Descargar de todos modos / Cancelar**.
   - Antes del primer byte: mismo nombre **y mismo tamaño exacto** que una
     existente → misma alerta. Cancelar la deja pausada sin bajar nada;
     confirmar la arranca. La descarga que ya tenías no se toca.

3. **Verificar checksum**
   - En una descarga completada, botón **Checksum**: calcula SHA-256 y MD5
     en bloques de 1 MiB fuera del hilo principal, con progreso.
   - Copiar cada resultado y pegar el esperado: dice **Coincide** o
     **No coincide**. Solo lee el archivo, no lo modifica.

4. **ZIP stream-extract remoto (experimental, opt-in, apagado por defecto)**
   - Dónde: pestaña de archivos comprimidos (TikiArchive) → activa
     **ZIP stream-extract remoto**, pega un link directo a un `.zip`,
     **Ver contenido**, elige archivos y **Extraer elegidos**.
   - Cómo: lee solo el final del ZIP y su directorio central con HTTP Range
     (incluye ZIP64), lista entradas con tamaño, y extrae archivo por archivo
     en bloques de 4 MiB descomprimiendo en streaming. **El ZIP completo
     nunca se guarda**: solo ocupa el contenido extraído, en una carpeta
     `<nombre>-stream` dentro de tu carpeta de descargas.
   - Seguridad: chequeo de espacio con el tamaño total elegido antes de
     bajar; rutas `../` rechazadas; enlaces simbólicos y entradas cifradas
     se marcan no soportadas; cada archivo se verifica por tamaño y CRC-32
     antes de guardarse (si no coincide, ese archivo no se guarda).
   - Reanudar: vuelve a correrlo y los archivos ya extraídos con CRC
     correcto se saltan. Cancelar conserva lo ya extraído.
   - Límites honestos: link directo sin cookies de sesión (GoFile/MediaFire
     con login no van por aquí, esos siguen por tu descarga normal); solo
     métodos stored y deflate; sin ZIP cifrado ni multi-disco; una sola
     conexión secuencial, o sea más lento que tu motor normal; si el
     servidor no acepta Range se detiene con error y no baja nada; mantén
     la app abierta durante la extracción.
   - Es un modo aparte: no usa ni toca el motor de descarga normal, sus
     segmentos ni su recuperación. El botón de extraer se desactiva si hay
     descargas activas, para no competir con tu descarga viva.

Extra: la versión mostrada en Ajustes decía v2.3.9 vieja; ahora dice
v2.5.11 (2511), igual que el proyecto.

## Qué no se agregó

- Nada de velocidad/hilos/cookies nuevos, ni keep-alive con ubicación, ni
  file locker, ni limpiar nombres automático.
- ZIP stream-extract no trae cookies ni reanudación a mitad de un archivo
  gigante: si se corta a mitad de un archivo, ese archivo se vuelve a bajar;
  los ya terminados se saltan.

## Compilar en tu Mac (todo en uno)

Guarda `TikiDownload_2511_lo_bueno.zip` en `~/Downloads/TIKIDOWLOAD` y pega:

```bash
cd ~/Downloads/TIKIDOWLOAD && unzip -o TikiDownload_2511_lo_bueno.zip -d TikiDownload_2511 && cd TikiDownload_2511 && chmod +x build_tikidownload.sh && ./build_tikidownload.sh && ls -lh build-output/TikiDownload_unsigned.ipa
```

## Probar sin arriesgar tu descarga actual

1. Instala el IPA **encima, sin borrar la app**, para conservar descargas,
   segmentos y ajustes. No pruebes nada nuevo con tu descarga grande viva:
   déjala terminar o pausada como está.
2. Prueba primero con un archivo chico: pega el mismo link dos veces y
   confirma que sale la alerta de duplicado; cancela y verifica que la
   primera sigue igual.
3. En una descarga completada chica, abre **Checksum**, copia el SHA-256,
   pégalo en el campo esperado y confirma que dice Coincide.
4. ZIP stream-extract: pruébalo con un ZIP chico de link directo, con la
   app abierta y sin descargas activas. Revisa que la carpeta
   `<nombre>-stream` traiga los archivos y que no se haya guardado el ZIP.
5. Si algo se ve raro, vuelve a instalar encima tu 2.5.10: tus datos y
   segmentos se conservan igual.

Nota honesta: esta versión no se compiló en Xcode de este lado (no hay Mac
aquí). Se verificó diff contra la 2.5.10 (solo chequeos previos y UI nueva),
llaves balanceadas y la lógica de lectura del directorio ZIP contra ZIPs de
prueba normal y ZIP64. La compilación real es la de tu Mac con el comando
de arriba; si Xcode marca un error, mándame el texto exacto y se corrige
sin tocar el motor.
