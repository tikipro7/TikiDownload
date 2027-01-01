# TikiDownload 2.5.12 bilingüe / bilingual

## Qué estaba mezclado / What was mixed
La app ya tenía selector Español/English y gran parte de la UI cambiaba, pero
quedaban textos fijos en un solo idioma:
- Español fijo en modo inglés: centro de recuperación, mensajes de
  DownloadManager (duplicados, espacio, 429, rangos, caché, estados),
  errores ZIP stream y DropDrive, títulos de pestaña, Live Activity
  («hilos», «Quedan», «Calculando tiempo»), subidas Buzzheavier/DropDrive.
- Inglés fijo en modo español: subtítulos Cloud/Anonymous/Direct, Account ID,
  errores de archivo/torrent, estado térmico y reporte de rendimiento.
- Textos bilingües pegados con « / » que se veían en ambos idiomas a la vez.
Ahora todo texto visible pasa por el idioma elegido. Errores ya guardados en
el historial conservan el idioma en que se generaron. La Live Activity sigue
el idioma del sistema (la extensión no lee el ajuste de la app).

## Cambiar idioma / Change language
Ajustes (engrane) → IDIOMA / LANGUAGE → Automático / English / Español.
Automático sigue el idioma del iPhone. El cambio se aplica sin reiniciar;
los mensajes nuevos salen en el idioma elegido.

## Comando todo en uno (zip en ~/Downloads/TIKIDOWLOAD)
```bash
cd ~/Downloads/TIKIDOWLOAD && unzip -o TikiDownload_2512_bilingue.zip -d TikiDownload_2512 && cd TikiDownload_2512 && chmod +x build_tikidownload.sh && ./build_tikidownload.sh && ls -lh build-output/TikiDownload_unsigned.ipa
```

## Prueba segura / Safe test
Instalar encima sin borrar la app (conserva descargas, ajustes y segmentos).
Probar primero con archivo chico: cambiar a English y revisar Ajustes,
Descargas y un duplicado; luego Español y lo mismo. No probar con una
descarga grande viva. Si algo se ve raro, reinstalar encima la 2.5.11.

Sin tocar velocidad, hilos, segmentos, cookies ni reanudar: solo textos
y el selector de idioma. No compilado en Xcode aquí (sin Mac); la
compilación real es en tu Mac.
