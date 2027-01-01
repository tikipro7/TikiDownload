# TikiDownload 2.5.15 — Actualización

## Novedades
- Interfaz renovada: fondo con acento, pestañas flotantes, velocidad protagonista con gráfica, tarjeta grande de pegar enlace y Ajustes agrupados con iconos.
- Extracción ampliada con libarchive: ZIP, RAR, 7Z, IPA, TAR y variantes, ISO, CAB, EPUB, APK, JAR, CPIO, RPM y más, incluidos archivos partidos, historial de extracciones y crear ZIP.
- ZIP stream-extract remoto: extrae archivo por archivo con Range sin guardar el ZIP completo.
- Checksum SHA-256 y MD5 en descargas completadas, con campo de valor esperado.
- Detector de duplicados y aviso de espacio libre antes de descargar.
- Bilingüe completo inglés/español: Automático / English / Español, cambio en vivo.
- Limpiador de caché propio en Ajustes, por categorías con tamaño, confirmación y protección de segmentos y descargas.
- No reiniciar a 0: una descarga a mitad no pierde segmentos ni progreso.

## Créditos
- UnFox (https://unfox.dev) como referencia de nivel de extracción.
- libarchive y bibliotecas de compresión: liblzma/XZ, zstd, lz4 y bzip2, con sus licencias.

## Compilar en Mac
Guarda el zip en `~/Downloads/TIKIDOWLOAD` y pega:

```bash
cd ~/Downloads/TIKIDOWLOAD && unzip -o TikiDownload_2515.zip -d TikiDownload_2515 && cd TikiDownload_2515 && chmod +x build_tikidownload.sh && ./build_tikidownload.sh 2>&1 | grep -E 'error:|BUILD'
```

Instala encima sin borrar la app para conservar descargas y datos. Prueba primero con archivos chicos.

**Instagram:** [@t_i_k_i_o_k](https://instagram.com/t_i_k_i_o_k)
**X:** [@t_i_k_i_o_k](https://x.com/t_i_k_i_o_k)

© 2026 Tiki. Todos los derechos reservados. All rights reserved.
