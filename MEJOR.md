# TikiDownload 2.5.10 — base anterior, sin reinicio a 0

Base: 2.5.9 original que tiki subió (`TikiDownload_v2_5_9_MEDIAFIRE_RECOVERY.zip`), sin la cadena de cambios 2.6.0-2.6.9. Velocidad, hilos, segmentos, adaptativo y cookies quedan tal como la 2.5.9.

Único arreglo:
- Compilación: `request?.value(...)` y `record.url == item.sourceURL.absoluteString` en restauración de tareas.
- No reiniciar a 0 a mitad de descarga: se adopta el layout guardado aunque cambie el conteo de segmentos; ningún camino automático borra segmentos ni pone el progreso en 0. Fallback de rangos, 429, error de red, validador cambiado o servidor sin rangos pausan conservando segmentos y progreso. Reanudar sin tareas ni bytes reutilizables prepara de nuevo en vez de quedarse en estado muerto; segmentos huérfanos se conservan sin preparar encima. Limpiar caché solo toca segmentos de descargas completadas.

Verificación: llaves balanceadas en los Swift; `cleanSegments` solo en completada, eliminar manual y definición; cero `receivedBytes = 0` / `progress = 0` automáticos. Sin compilar en Xcode ni probar en dispositivo.
