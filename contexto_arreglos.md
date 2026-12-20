# Contexto de arreglos (para futuras sesiones)

## 2026-12-20 — Sync NewPipeExtractor v0.27.2 falla (issue #8)

**Síntoma:** el workflow `NewPipeExtractor sync & release` falla en `assembleRelease`
(no es un cambio de API, `NewPipeBridge.kt` no es la causa):

```
Module was compiled with an incompatible version of Kotlin.
The binary version of its metadata is 2.5.0, expected version is 2.2.0.
```

**Causa:** NewPipeExtractor v0.27.2 está compilado con Kotlin 2.5.0 (y arrastra
`kotlin-stdlib 2.5.0`); el proyecto usaba el plugin Kotlin 2.2.20.

**Arreglo:** `android/settings.gradle.kts` → `org.jetbrains.kotlin.android` de `2.2.20` a `2.5.0`.
Compatibilidad (tabla oficial KGP): Gradle 8.14–9.8.1 (usamos 8.14.3), AGP 8.8.2–9.4.1 (usamos 8.13.0).
Verificado en local con `flutter build apk --release` (Flutter 3.44.6) usando NewPipe v0.27.1.

**Regla general:** si una release nueva de NewPipeExtractor falla con "incompatible version of Kotlin",
subir el plugin Kotlin al de esa release (comprobar Gradle/AGP en la tabla de kotlinlang.org
"Gradle configure project") antes de tocar `NewPipeBridge.kt`.

## Proyecto hermano: Soniloco

`D:\Documentos\_Android\_AndroidStudioApps\Soniloco` (repo `dskmusic/soniloko`), Kotlin/Compose.
Usa NewPipeExtractor con su propio workflow `Check NewPipeExtractor & Release`.
Versiones (2026-12-20): Kotlin 2.1.0, AGP 8.7.3, Gradle 8.9, NewPipe v0.26.3 en
`gradle/libs.versions.toml`.

- Su fallo del 2026-12-20 fue **otro**: HTTP 429 de Maven Central (transitorio), no Kotlin. Se reintenta y ya.
- **Ojo:** al llegar a NewPipe v0.27.x tendrá el mismo problema de Kotlin 2.5.0, y ahí
  necesitará subir Gradle (≥ 8.14), AGP (≥ 8.8.2) y Kotlin (2.5.0) a la vez.
- Su árbol de trabajo suele tener cambios sin commitear del usuario: no hacer `git add -A` allí.
