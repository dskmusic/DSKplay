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

## Proyecto hermano: Soniloco (mismo problema, arreglado el 2026-12-20)

`D:\Documentos\_Android\_AndroidStudioApps\Soniloco` (repo `dskmusic/soniloko`), Kotlin/Compose.
Workflow propio `Check NewPipeExtractor & Release`; versiones en `gradle/libs.versions.toml`.

- El run del 2026-12-20 11:45 falló primero con HTTP 429 de Maven Central (transitorio). Al reintentar salió
  el mismo error de Kotlin 2.5.0 que en DSKplay (`FirIncompatibleClassExpressionChecker ... source must not be null`).
- Arreglo (commit `1763a84`): Kotlin 2.1.0 -> 2.5.0, AGP 8.7.3 -> 8.13.0, Gradle 8.9 -> 8.14.3
  (KGP 2.5.0 exige Gradle >= 8.14 y AGP >= 8.8.2), y en `app/build.gradle.kts` se cambió
  `kotlinOptions { jvmTarget = "17" }` (ya es error en Kotlin 2.5) por
  `kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }`.
- Verificado con `./gradlew assembleRelease` en un clon limpio. Se hizo en clon porque la carpeta de Soniloco
  iba 6 commits por detrás del remoto y tiene cambios del usuario sin commitear
  (**no hacer `git add -A` ni `git pull` a ciegas allí**; el workflow sube commits `chore: release ...`).
  Pendiente para el usuario: traer a su carpeta local el commit `1763a84` (`git pull`) cuando tenga limpio el árbol.

## Trucos de entorno (Windows de este usuario)

- La shell tiene Java 25: Gradle 8.14 no lo soporta. Para Gradle a mano usar
  `JAVA_HOME=D:/Documentos/_Android/_AndroidStudio/jbr` (JDK 21 de Android Studio).
- Compilar DSKplay en local: `D:\flutter\bin\flutter.bat build apk --release` (es el acceso directo
  `iCompilar release local.lnk` de la raíz).
- `rtk` no está en el PATH del bash de Claude: usar los comandos sin prefijo.
- Ver por qué falla un run: `gh run view <id> --repo <repo> --log-failed` y buscar `e: ` / `incompatible`.
