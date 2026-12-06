# TikiDownload

**Gestor avanzado de descargas para iOS.**

TikiDownload es una aplicación nativa para iPhone desarrollada en Swift y SwiftUI, diseñada para ofrecer descargas de alto rendimiento, administración eficiente de archivos y una experiencia de usuario moderna.

Su motor de descarga multihilo adaptativo permite gestionar archivos de gran tamaño, optimizando el uso de la conexión, la memoria y el almacenamiento del dispositivo.

## Características principales

- Motor de descarga multihilo adaptativo.
- Soporte para descargas de gran tamaño, incluyendo archivos superiores a 60 GB.
- Pausa y reanudación de descargas.
- Navegador web integrado con múltiples pestañas.
- Detección automática de enlaces de descarga.
- Conservación del nombre original de los archivos.
- Selección de carpetas de destino.
- Integración con la aplicación Archivos de iOS.
- Velocidad, progreso, tiempo restante e hilos activos en tiempo real.
- Gestión inteligente de errores HTTP 429.
- Live Activities y Dynamic Island.
- Notificaciones de descargas completadas.
- Interfaz con diseño Liquid Glass.
- Personalización de colores e idioma.
- Administración de almacenamiento y caché.

## Sistema inteligente de recuperación

TikiDownload incorpora un centro de recuperación diseñado para rescatar descargas interrumpidas, incluso cuando las tareas originales de red ya no están disponibles.

- Detección de segmentos almacenados localmente.
- Recuperación manual y automática.
- Ensamblado asíncrono de archivos.
- Procesamiento mediante bloques de memoria de 1 MB.
- Verificación del tamaño y orden de los segmentos.
- Protección contra ensamblados duplicados.
- Limpieza segura de archivos temporales.
- Exportación de diagnósticos técnicos.
- Visualización del progreso, velocidad de escritura y tiempo restante.

## Versión 1.7.28 — Async Recovery

Esta actualización introduce un sistema de ensamblado asíncrono orientado a reducir el consumo de memoria y evitar bloqueos de la interfaz durante la finalización de archivos de gran tamaño.

El nuevo sistema permite recuperar archivos pendientes de ensamblado sin necesidad de reiniciar completamente la descarga, siempre que los segmentos necesarios permanezcan disponibles.

## Tecnologías

- Swift
- SwiftUI
- URLSession
- WebKit
- ActivityKit
- WidgetKit
- Swift Concurrency
- Foundation
- Xcode

## Objetivos del proyecto

- Maximizar el rendimiento de las descargas.
- Reducir el consumo de memoria RAM.
- Mejorar la estabilidad durante transferencias de gran tamaño.
- Evitar la pérdida de progreso ante cierres inesperados.
- Ofrecer una experiencia completamente integrada con iOS.

## Estado del desarrollo

- **Versión actual:** 1.7.28
- **Nombre de versión:** Async Recovery
- **Plataforma:** iOS
- **Arquitectura:** ARM64
- **Estado:** Desarrollo activo

TikiDownload continúa evolucionando mediante optimizaciones de rendimiento, estabilidad y recuperación de archivos.

**Desarrollado por Tiki.**
