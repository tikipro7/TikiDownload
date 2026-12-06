
## v1.5.4 — nombres originales y control HTTP 429
- Recupera el nombre del archivo desde `Content-Disposition` (`filename*` y `filename`) y `URLResponse.suggestedFilename`.
- Si el servidor entrega una URL UUID pero MIME conocido, agrega una extensión coherente (ZIP, 7z, RAR o PDF).
- Conserva el nombre sugerido antes de ensamblar segmentos y al guardar descargas de una sola conexión.
- Si un segmento recibe HTTP 429, cancela las otras conexiones, limpia segmentos parciales y reintenta con una sola conexión tras espera exponencial / `Retry-After`.
- Limita los reintentos automáticos a cuatro; si persiste el 429, muestra el motivo sin marcar completado.
- La comprobación de firma ZIP usa ahora el nombre final, no la extensión temporal `.download`.

## v1.7.25
Expanded Dynamic Island: centered metrics, compact ring, middle truncation and inset progress bar. Download engine unchanged.
