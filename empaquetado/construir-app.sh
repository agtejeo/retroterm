#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Alfonso García Tejeo <agtejeo@ugr.es>
#
# Construye RetroTerm.app para macOS y la instala en ~/Applications.
#
# Uso, desde la carpeta del proyecto (solo en macOS):
#   ./empaquetado/construir-app.sh                 # instala en ~/Applications
#   ./empaquetado/construir-app.sh /Applications   # u otra carpeta
#
# Para actualizar la app tras cambiar el código, se vuelve a ejecutar.
#
# Una aplicación de macOS es solo una CARPETA con una estructura fija:
#
#   RetroTerm.app/Contents/
#   ├─ Info.plist          nombre, identificador, versión, icono
#   ├─ MacOS/lanzador      script zsh: carga tu entorno y llama a...
#   ├─ MacOS/arranque      ...script zsh: apunta GTK a lo de dentro y arranca...
#   ├─ MacOS/retroterm     ...el ejecutable de `cargo build --release`
#   ├─ Frameworks/         GTK 4, VTE y todas sus bibliotecas (.dylib)
#   └─ Resources/          icono (.icns), fuente VT323, iconos de GTK,
#                          esquemas de GSettings y el cargador de SVG
#
# (El lanzador NO puede llamarse «RetroTerm»: el disco de macOS no distingue
# mayúsculas de minúsculas, y pisaría al ejecutable «retroterm».)
#
# Desde la 0.32.0 la app es AUTÓNOMA: lleva dentro GTK 4, VTE y lo que
# necesitan, copiados de Homebrew. Para CONSTRUIRLA hace falta Homebrew;
# para USARLA, en otro Mac, no. Eso sí: solo funciona en la versión de
# macOS para la que Homebrew compiló sus bibliotecas, o en una posterior
# (el script lo calcula y lo pone en Info.plist).

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Este script es para macOS. En Linux: construir-rpm.sh o construir-deb.sh" >&2
    exit 1
fi

PROYECTO="$(cd "$(dirname "$0")/.." && pwd)"
EMPAQUETADO="$PROYECTO/empaquetado"
DESTINO="${1:-$HOME/Applications}"
VERSION="$(grep -m1 '^version' "$PROYECTO/Cargo.toml" | sed -E 's/.*"(.*)".*/\1/')"
echo ">> RetroTerm $VERSION para macOS ($(uname -m))"

for orden in cargo rsvg-convert iconutil brew glib-compile-schemas; do
    if ! command -v "$orden" >/dev/null 2>&1; then
        echo "Falta «$orden». Mira «Compilar desde el código» en el README" \
             "(rsvg-convert viene con: brew install librsvg)." >&2
        exit 1
    fi
done

# ---- 1. Compilar optimizado (el binario queda en target/release/retroterm)
echo ">> Compilando (cargo build --release)..."
(cd "$PROYECTO" && cargo build --release)

# ---- 2. Montar la app en una carpeta TEMPORAL
#
# No dentro del proyecto (p. ej. target/app): Spotlight indexa esa carpeta y
# Launchpad mostraría DOS RetroTerm, la instalada y la copia de trabajo.
# `mktemp -d` crea una carpeta vacía con nombre único en /tmp; `trap ... EXIT`
# la borra al terminar el script, tanto si acaba bien como si falla.
TRABAJO="$(mktemp -d)"
trap 'rm -rf "$TRABAJO"' EXIT
APP_TMP="$TRABAJO/RetroTerm.app"
# Restos de la 0.29.0, que montaba la app en target/app: se quitan, y se
# le dice a macOS que olvide esa copia («lsregister -u»).
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [[ -d "$PROYECTO/target/app" ]]; then
    [[ -x "$LSREGISTER" ]] && "$LSREGISTER" -u "$PROYECTO/target/app/RetroTerm.app" 2>/dev/null || true
    rm -rf "$PROYECTO/target/app"
fi
mkdir -p "$APP_TMP/Contents/MacOS" "$APP_TMP/Contents/Resources"
cp "$PROYECTO/target/release/retroterm" "$APP_TMP/Contents/MacOS/retroterm"

# El lanzador. Al abrir una app desde el Finder o el Dock, macOS NO lee tu
# ~/.zprofile: no habría PATH de Homebrew, y las pestañas empezarían en «/».
# Por eso arrancamos RetroTerm a través de tu shell como shell de inicio de
# sesión (-l), igual que al abrir una terminal, y desde tu carpeta personal.
# (Las comillas en 'EOF' evitan que bash sustituya nada al escribirlo.)
cat > "$APP_TMP/Contents/MacOS/lanzador" <<'EOF'
#!/bin/zsh
# Lanzador de RetroTerm.app (lo genera empaquetado/construir-app.sh).
# ${0:A:h} = carpeta de este script, con la ruta completa (zsh).
arranque="${0:A:h}/arranque"
# La shell de tu usuario, según el sistema (SHELL puede faltar desde el Finder).
shell_usuario="$(dscl . -read "$HOME" UserShell 2>/dev/null | awk '{print $2}')"
export SHELL="${shell_usuario:-/bin/zsh}"
cd "$HOME"
# `exec`: la shell se convierte en el arranque (mismo proceso), sin quedarse
# esperando detrás. Dentro de -c, "$0" es el primer argumento tras la orden.
exec "$SHELL" -l -c 'exec "$0"' "$arranque"
EOF

# El arranque va DESPUÉS de la shell de inicio de sesión, para que nada de tu
# ~/.zprofile pise estas variables. Le dicen a GTK y compañía que busquen
# sus datos dentro de la app y no en /opt/homebrew (que puede no existir).
cat > "$APP_TMP/Contents/MacOS/arranque" <<'EOF'
#!/bin/zsh
# Arranque de RetroTerm.app (lo genera empaquetado/construir-app.sh).
# ${0:A:h:h} = carpeta Contents de la app (:h sube un nivel).
contents="${0:A:h:h}"
recursos="$contents/Resources"
# Iconos (Adwaita, hicolor): GTK los busca en $XDG_DATA_DIRS/icons.
export XDG_DATA_DIRS="$recursos/share"
# Esquemas de GSettings (los ajustes internos de GTK).
export GSETTINGS_SCHEMA_DIR="$recursos/share/glib-2.0/schemas"
# Módulos de GIO: ninguno (carpeta vacía), para no cargar los de Homebrew.
export GIO_MODULE_DIR="$recursos/gio-modules"
# Cargador de SVG de gdk-pixbuf. Su lista (loaders.cache) exige rutas
# absolutas, y la app puede estar en cualquier carpeta: se genera aquí,
# cambiando @CONTENTS@ por la ruta real.
cache="${TMPDIR:-/tmp}/retroterm-loaders.cache"
sed "s|@CONTENTS@|$contents|g" "$recursos/loaders.cache.in" > "$cache"
export GDK_PIXBUF_MODULE_FILE="$cache"
exec "$contents/MacOS/retroterm" "$@"
EOF
chmod +x "$APP_TMP/Contents/MacOS/lanzador" "$APP_TMP/Contents/MacOS/arranque"

# ---- 2b. Meter dentro GTK 4, VTE y todas sus bibliotecas
#
# Un ejecutable de macOS guarda la RUTA COMPLETA de cada biblioteca que usa
# (míralo con «otool -L»): /opt/homebrew/opt/gtk4/lib/libgtk-4.1.dylib, etc.
# Para que la app no dependa de Homebrew:
#   1. copiamos cada biblioteca en Contents/Frameworks, y las que ella usa,
#      y las que usan esas... (recorrido completo, con una cola);
#   2. con install_name_tool cambiamos cada ruta por
#      @executable_path/../Frameworks/<nombre>, que dyld resuelve partiendo
#      de donde esté el ejecutable (MacOS/retroterm), sea cual sea la carpeta.
echo ">> Metiendo GTK 4 y VTE dentro de la app..."
HB="$(brew --prefix)"
FW="$APP_TMP/Contents/Frameworks"
RES="$APP_TMP/Contents/Resources"
CARGADORES="$FW/gdk-pixbuf-loaders"
mkdir -p "$FW" "$CARGADORES" "$RES/gio-modules"

# Cola de pendientes: pares «original|copia». Del original sacamos su
# carpeta (para resolver @rpath y @loader_path); la copia es la que se toca.
# install_name_tool avisa de que la firma deja de valer (volvemos a firmar al
# final): ese aviso se filtra; cualquier OTRO error se ve y para el script.
renombrar() {
    install_name_tool "$@" 2> >(grep -v 'invalidate the code signature' >&2)
}
pendientes=()
copiar_dylib() {      # $1 = ruta del original, $2 = nombre dentro de Frameworks
    if [[ ! -f "$FW/$2" ]]; then
        cp -L "$1" "$FW/$2"
        chmod u+w "$FW/$2"
        renombrar -id "@executable_path/../Frameworks/$2" "$FW/$2"
        pendientes+=("$(realpath "$1")|$FW/$2")
    fi
}
pendientes+=("$PROYECTO/target/release/retroterm|$APP_TMP/Contents/MacOS/retroterm")
# El cargador de SVG (librsvg) no lo enlaza nadie: gdk-pixbuf lo abre al vuelo.
cp -L "$HB/lib/gdk-pixbuf-2.0/2.10.0/loaders/libpixbufloader_svg.so" "$CARGADORES/"
chmod u+w "$CARGADORES/libpixbufloader_svg.so"
renombrar -id "@executable_path/../Frameworks/gdk-pixbuf-loaders/libpixbufloader_svg.so" \
    "$CARGADORES/libpixbufloader_svg.so"
pendientes+=("$(realpath "$HB/lib/gdk-pixbuf-2.0/2.10.0/loaders/libpixbufloader_svg.so")|$CARGADORES/libpixbufloader_svg.so")

while (( ${#pendientes[@]} > 0 )); do
    par="${pendientes[0]}"
    pendientes=("${pendientes[@]:1}")       # quitar el primero de la cola
    original="${par%%|*}"                   # lo de antes de «|»
    copia="${par#*|}"                       # lo de después
    # otool -L: una dependencia por línea, tras un tabulador; «tail -n +2»
    # salta la cabecera y «awk» se queda con la ruta (sin la versión). En
    # una biblioteca, la primera es ella misma, pero ya la renombramos a
    # @executable_path/... y el «case» de abajo la salta.
    for dep in $(otool -L "$copia" | tail -n +2 | awk '{print $1}'); do
        nombre="$(basename "$dep")"
        case "$dep" in
            "$HB"/*)
                origen="$dep" ;;
            @rpath/*|@loader_path/*)
                origen="$(dirname "$original")/$nombre"
                [[ -f "$origen" ]] || origen="$HB/lib/$nombre" ;;
            *) continue ;;                  # del sistema (/usr/lib, /System)
        esac
        copiar_dylib "$origen" "$nombre"
        renombrar -change "$dep" "@executable_path/../Frameworks/$nombre" "$copia"
    done
done
echo "   $(ls "$FW" | grep -c dylib) bibliotecas en Contents/Frameworks"

# Lista de cargadores de gdk-pixbuf: la entrada del SVG de Homebrew, con la
# ruta cambiada por @CONTENTS@ (el arranque pone la de verdad).
awk -v RS= '/libpixbufloader_svg/' "$HB/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache" \
    | sed -E '1s|^".*"$|"@CONTENTS@/Frameworks/gdk-pixbuf-loaders/libpixbufloader_svg.so"|' \
    > "$RES/loaders.cache.in"

# Iconos: Adwaita (los botones *-symbolic y los de GTK) y hicolor (base).
mkdir -p "$RES/share/icons" "$RES/share/glib-2.0/schemas"
cp -RL "$HB/share/icons/Adwaita" "$HB/share/icons/hicolor" "$RES/share/icons/"
# Esquemas de GSettings de GTK 4, compilados (gschemas.compiled).
cp "$HB"/share/glib-2.0/schemas/org.gtk.gtk4.Settings.*.gschema.xml "$RES/share/glib-2.0/schemas/"
glib-compile-schemas "$RES/share/glib-2.0/schemas"

# Fuente VT323 (SIL OFL 1.1) dentro de la app: ATSApplicationFontsPath (en
# Info.plist) hace que macOS la cargue solo para este programa, sin
# instalarla. No va en git (.gitignore): se descarga la primera vez.
FUENTES_URL="https://github.com/google/fonts/raw/main/ofl/vt323"
if [[ ! -f "$EMPAQUETADO/VT323-Regular.ttf" || ! -f "$EMPAQUETADO/OFL-VT323.txt" ]]; then
    echo ">> Descargando la fuente VT323..."
    curl -fsSL -o "$EMPAQUETADO/VT323-Regular.ttf" "$FUENTES_URL/VT323-Regular.ttf"
    curl -fsSL -o "$EMPAQUETADO/OFL-VT323.txt" "$FUENTES_URL/OFL.txt"
fi
mkdir -p "$RES/Fonts"
cp "$EMPAQUETADO/VT323-Regular.ttf" "$EMPAQUETADO/OFL-VT323.txt" "$RES/Fonts/"

# Versión mínima de macOS: la mayor de las que piden las bibliotecas
# (LC_BUILD_VERSION → «minos»). Homebrew compila para TU macOS.
MINIMO="$(find "$FW" "$APP_TMP/Contents/MacOS/retroterm" -type f \( -name '*.dylib' -o -name '*.so' -o -name retroterm \) \
    -exec otool -l {} \; | awk '/minos/ {print $2}' | sort -t. -k1,1n -k2,2n | tail -1)"
echo "   Funcionará en macOS $MINIMO o posterior"

cat > "$APP_TMP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                 <string>RetroTerm</string>
    <key>CFBundleDisplayName</key>          <string>RetroTerm</string>
    <key>CFBundleIdentifier</key>           <string>es.personal.RetroTerm</string>
    <key>CFBundleExecutable</key>           <string>lanzador</string>
    <key>CFBundleIconFile</key>             <string>RetroTerm</string>
    <key>CFBundlePackageType</key>          <string>APPL</string>
    <key>CFBundleShortVersionString</key>   <string>$VERSION</string>
    <key>CFBundleVersion</key>              <string>$VERSION</string>
    <key>CFBundleDevelopmentRegion</key>    <string>es</string>
    <key>LSMinimumSystemVersion</key>       <string>$MINIMO</string>
    <key>ATSApplicationFontsPath</key>      <string>Fonts</string>
    <key>LSApplicationCategoryType</key>    <string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key>      <true/>
    <key>NSHumanReadableCopyright</key>     <string>© 2026 Alfonso García Tejeo · GPL-3.0-or-later</string>
</dict>
</plist>
EOF

# ---- 3. Icono: del SVG a un .icns (todos los tamaños que pide macOS)
echo ">> Generando el icono..."
ICONSET="$TRABAJO/RetroTerm.iconset"
mkdir -p "$ICONSET"
for tamano in 16 32 128 256 512; do
    doble=$((tamano * 2))
    rsvg-convert -w "$tamano" -h "$tamano" "$EMPAQUETADO/es.personal.RetroTerm.svg" \
        -o "$ICONSET/icon_${tamano}x${tamano}.png"
    rsvg-convert -w "$doble" -h "$doble" "$EMPAQUETADO/es.personal.RetroTerm.svg" \
        -o "$ICONSET/icon_${tamano}x${tamano}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$APP_TMP/Contents/Resources/RetroTerm.icns"

# Firma "ad hoc" (sin certificado): en Apple Silicon todo código tiene que ir
# firmado, y install_name_tool ha roto la firma de cada biblioteca. Primero
# las de dentro, una a una, y luego la app entera. No es una firma de Apple:
# en OTRO Mac, el aviso de Gatekeeper sigue saliendo (ver el README).
echo ">> Firmando (ad hoc)..."
find "$FW" -type f \( -name '*.dylib' -o -name '*.so' \) -exec codesign --force --sign - {} \; 2>/dev/null
# Lo que hay en MacOS/ aparte del ejecutable principal (lanzador) se firma
# suelto, también el script «arranque».
codesign --force --sign - "$APP_TMP/Contents/MacOS/retroterm" "$APP_TMP/Contents/MacOS/arranque" 2>/dev/null
codesign --force --sign - "$APP_TMP"
codesign --verify --deep --strict "$APP_TMP"

# ---- 4. Instalar (sustituye la versión anterior, si la hay)
mkdir -p "$DESTINO"
rm -rf "$DESTINO/RetroTerm.app"
cp -R "$APP_TMP" "$DESTINO/"
# Avisar a macOS de que la app (y su icono) han cambiado.
[[ -x "$LSREGISTER" ]] && "$LSREGISTER" -f "$DESTINO/RetroTerm.app" || true

# ---- 5. Fuente VT323 también en el sistema, si no está ya instalada. La
# app ya la lleva dentro; esto es para «cargo run», que no es la app.
if ! ls "$HOME/Library/Fonts" /Library/Fonts 2>/dev/null | grep -qi 'vt323'; then
    mkdir -p "$HOME/Library/Fonts"
    cp "$EMPAQUETADO/VT323-Regular.ttf" "$HOME/Library/Fonts/"
    echo ">> Fuente VT323 instalada en ~/Library/Fonts"
fi

echo ">> Listo: $DESTINO/RetroTerm.app"
echo "   Ábrela desde Launchpad o Spotlight; para el Dock: clic derecho en su"
echo "   icono mientras está abierta → Opciones → Mantener en el Dock."
