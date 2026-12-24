<p align="center">
  <img src="Resources/logo.png" width="140" alt="DroidMirror Logo" />
</p>

<h1 align="center">DroidMirror</h1>

<p align="center">
  App nativa de macOS (SwiftUI + VideoToolbox + ADB) para controlar uno o varios teléfonos Android por <strong>Wi-Fi sin cables</strong>, en ventanas compactas estilo <em>iPhone Mirroring</em>.
</p>

---

## Descarga rápida (gratis)

1. Ve a la sección [**Releases**](../../releases) y descarga **`DroidMirror-macOS.zip`**.
2. Descomprime el archivo y arrastra **`DroidMirror.app`** a tu carpeta **Aplicaciones**.
3. Si macOS muestra un aviso de desarrollador no verificado la primera vez, haz clic derecho sobre la app → **Abrir** (o permite la ejecución en *Ajustes del Sistema → Privacidad y seguridad*).

> **`DroidMirror.app` ya incluye `adb` y `scrcpy-server` v5.2**, así que no necesitas instalar nada por terminal.

---

## Características

- **100% Wi-Fi sin cables (Android 11+)**: vincula con **Código QR** o **Código de 6 dígitos** (con paso automático de conexión incluso en redes donde mDNS está bloqueado).
- **Soporte Android 10 o inferior**: conecta por USB una sola vez y pulsa **Pasar a Wi-Fi** para seguir sin cable.
- **Varios teléfonos al mismo tiempo**: abre múltiples ventanas compactas lado a lado y ponles **apodos personalizados** para distinguir cada dispositivo.
- **Interfaz compacta estilo iPhone Mirroring**: ventana ajustada al tamaño de la pantalla del teléfono con el panel lateral de controles oculto bajo el botón **`≡`**.
- **Video fluido por hardware (`VideoToolbox`)**: decodificación H.264 nativa con baja latencia.
- **Control completo desde tu Mac**:
  - Clic, arrastre táctil, scroll fluido con trackpad y clic derecho como **Atrás / Encender pantalla**.
  - Teclado completo en español (`ñ`, acentos) y atajos (`⌘H` Inicio, `⌘⌫` Atrás, `⌘S` Recientes, `⌘C`/`⌘V` Portapapeles).
  - Apagar la pantalla física del teléfono mientras lo controlas desde la Mac.
  - Arrastrar y soltar archivos (se guardan en `/sdcard/Download/`) o `.apk` (se instalan automáticamente).
  - Captura de pantalla directa al Escritorio y portapapeles, además de lanzador de apps instaladas.

---

## Cómo conectar tu Android

1. En tu Android ve a **Ajustes → Acerca del teléfono** y toca 7 veces en **Número de compilación** (o *Versión de MIUI/HyperOS* en Xiaomi).
2. Entra a **Ajustes → Opciones de desarrollador** y activa **Depuración inalámbrica** (y **Depuración USB** si vas a usar cable).
3. Abre **DroidMirror** en tu Mac, pulsa **Vincular Wi-Fi** y sigue los pasos en pantalla.

> **Nota para teléfonos Xiaomi / Redmi / POCO (MIUI / HyperOS):** si puedes ver la pantalla pero no te deja hacer clic ni escribir, activa también **Depuración USB (Ajustes de seguridad)** dentro de *Opciones de desarrollador* y vuelve a conectar.

---

## Compilar desde el código fuente

Requisitos: macOS 14.0+, Xcode / Swift 6+.

```bash
# Ejecutar pruebas unitarias
swift test --disable-sandbox

# Empaquetar DroidMirror.app (incluyendo adb y AppIcon.icns) y generar .zip
chmod +x scripts/build_app.sh
./scripts/build_app.sh --bundle-adb --zip
```

Los binarios generados quedan en `dist/DroidMirror.app` y `dist/DroidMirror-macOS.zip`.

---

## Créditos y licencias

- DroidMirror se publica bajo licencia **MIT** ([LICENSE](LICENSE)).
- Utiliza [scrcpy-server](https://github.com/Genymobile/scrcpy) v5.2 (Apache-2.0) y Android Platform Tools `adb` (Apache-2.0).
