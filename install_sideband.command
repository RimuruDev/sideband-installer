#!/bin/bash
#
# Sideband installer for macOS.
#
# The official releases page (github.com/markqvist/Sideband/releases) does not
# always ship a .dmg for the latest version. This script installs Sideband the
# way the project's own README recommends for macOS "advanced setups" - via
# pip, into an isolated virtualenv - and wraps it in a real Sideband.app so it
# behaves like a normal double-clickable application, no Terminal required
# after the first run.
#
# Safe to re-run: re-running this script updates Sideband to the latest
# version on PyPI and rebuilds the app bundle.

set -u

APP_SUPPORT_DIR="$HOME/Library/Application Support/Sideband"
VENV_DIR="$APP_SUPPORT_DIR/venv"
STAGING_APP="$APP_SUPPORT_DIR/Sideband.app"

pause_on_exit() {
    status=$?
    echo
    if [ "$status" -ne 0 ]; then
        echo "Установка прервана (код ошибки $status). Смотрите сообщение об ошибке выше."
    fi
    read -n 1 -s -r -p "Нажмите любую клавишу, чтобы закрыть это окно..."
    echo
}
trap pause_on_exit EXIT

echo "================================================"
echo "  Установка Sideband для macOS"
echo "================================================"
echo

# ---------------------------------------------------------------------------
# 1. Find a Python interpreter compatible with Kivy (Sideband's GUI toolkit).
#    As of mid-2026, Kivy has no published wheels for Python 3.13/3.14, so we
#    specifically look for 3.9-3.12 rather than trusting whatever "python3"
#    happens to resolve to.
# ---------------------------------------------------------------------------
PYTHON_BIN=""

for name in python3.12 python3.11 python3.10 python3.9; do
    for candidate in \
        "/opt/homebrew/bin/$name" \
        "/usr/local/bin/$name" \
        "/Library/Frameworks/Python.framework/Versions/${name#python}/bin/$name" \
        "$(command -v "$name" 2>/dev/null || true)"
    do
        if [ -n "$candidate" ] && [ -x "$candidate" ]; then
            PYTHON_BIN="$candidate"
            break 2
        fi
    done
done

if [ -z "$PYTHON_BIN" ] && command -v python3 >/dev/null 2>&1; then
    ver="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo 0.0)"
    minor="${ver#3.}"
    if [ "${ver%%.*}" = "3" ] && [ "$minor" -ge 9 ] 2>/dev/null && [ "$minor" -le 12 ] 2>/dev/null; then
        PYTHON_BIN="$(command -v python3)"
    fi
fi

if [ -z "$PYTHON_BIN" ]; then
    echo "Не найден подходящий Python (нужна версия 3.9-3.12)."
    echo "Kivy - библиотека, которую использует Sideband для интерфейса, - пока"
    echo "не имеет готовых сборок для Python 3.13/3.14."
    echo
    echo "Установите Python 3.12 одним из способов:"
    echo "  - через Homebrew:  brew install python@3.12"
    echo "  - или скачайте установщик:"
    echo "    https://www.python.org/downloads/release/python-3127/"
    echo
    echo "После установки запустите этот файл ещё раз."
    exit 1
fi

echo "Использую интерпретатор: $PYTHON_BIN"
"$PYTHON_BIN" --version

# ---------------------------------------------------------------------------
# 2. Create (or reuse) an isolated virtualenv. This keeps Sideband and its
#    dependencies (Kivy, RNS, LXMF, LXST, ...) completely separate from any
#    system or Homebrew Python, and sidesteps the "externally-managed-
#    environment" pip error entirely.
# ---------------------------------------------------------------------------
mkdir -p "$APP_SUPPORT_DIR"

if [ ! -x "$VENV_DIR/bin/python3" ]; then
    echo
    echo "Создаю изолированное окружение Python в:"
    echo "  $VENV_DIR"
    "$PYTHON_BIN" -m venv "$VENV_DIR"
fi

VENV_PY="$VENV_DIR/bin/python3"

# ---------------------------------------------------------------------------
# 3. Install/update Sideband from PyPI (package name is "sbapp").
# ---------------------------------------------------------------------------
echo
echo "Устанавливаю/обновляю Sideband из PyPI (пакет sbapp)..."
"$VENV_PY" -m pip install --upgrade pip
"$VENV_PY" -m pip install --upgrade sbapp

SITE_PACKAGES="$("$VENV_PY" -c 'import sysconfig; print(sysconfig.get_path("purelib"))')"
VERSION="$("$VENV_PY" -m pip show sbapp 2>/dev/null | awk -F': ' '/^Version:/{print $2}')"
if [ -z "$VERSION" ]; then
    VERSION="unknown"
fi

# ---------------------------------------------------------------------------
# 4. Patch a known macOS crash-on-launch bug: current pyobjus versions return
#    `bytes` from ObjC UTF8String() calls, but Sideband's bundled plyer
#    storagepath module expects `str`, which crashes os.path.join() with
#    "TypeError: Can't mix strings and bytes in path components" before any
#    window appears. Confirmed present in sbapp 1.9.7 with pyobjus 1.2.4.
#    Patch is idempotent, so re-running this script after a pip upgrade
#    (which restores the unpatched file) re-applies it automatically.
# ---------------------------------------------------------------------------
STORAGEPATH_FILE="$SITE_PACKAGES/sbapp/plyer/platforms/macosx/storagepath.py"

if [ -f "$STORAGEPATH_FILE" ] && ! grep -q "UTF8String().decode" "$STORAGEPATH_FILE"; then
    echo
    echo "Применяю исправление известной ошибки macOS (bytes/str в pyobjus)..."
    "$VENV_PY" - "$STORAGEPATH_FILE" <<'PYEOF'
import sys
path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    src = f.read()
patched = src.replace(".UTF8String()", ".UTF8String().decode('utf-8')")
with open(path, "w", encoding="utf-8") as f:
    f.write(patched)
PYEOF
fi

# ---------------------------------------------------------------------------
# 5. Build a real Sideband.app bundle around the venv, so Sideband shows up
#    and behaves like a normal macOS application (Dock icon, Launchpad, no
#    Terminal window needed to run it day to day).
# ---------------------------------------------------------------------------
echo
echo "Собираю Sideband.app..."
rm -rf "$STAGING_APP"
mkdir -p "$STAGING_APP/Contents/MacOS" "$STAGING_APP/Contents/Resources"

ICON_SRC="$SITE_PACKAGES/sbapp/assets/icon.icns"
if [ -f "$ICON_SRC" ]; then
    cp "$ICON_SRC" "$STAGING_APP/Contents/Resources/icon.icns"
fi

cat > "$STAGING_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Sideband</string>
    <key>CFBundleDisplayName</key><string>Sideband</string>
    <key>CFBundleIdentifier</key><string>io.unsigned.sideband</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleExecutable</key><string>Sideband</string>
    <key>CFBundleIconFile</key><string>icon.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

cat > "$STAGING_APP/Contents/MacOS/Sideband" <<LAUNCH
#!/bin/bash
exec "$VENV_DIR/bin/python3" -m sbapp.main "\$@"
LAUNCH
chmod +x "$STAGING_APP/Contents/MacOS/Sideband"

# ---------------------------------------------------------------------------
# 6. Install the app bundle: prefer /Applications, fall back to
#    ~/Applications if the current user can't write there.
# ---------------------------------------------------------------------------
TARGET_DIR="/Applications"
if [ ! -w "$TARGET_DIR" ]; then
    TARGET_DIR="$HOME/Applications"
    mkdir -p "$TARGET_DIR"
fi

rm -rf "$TARGET_DIR/Sideband.app"
cp -R "$STAGING_APP" "$TARGET_DIR/Sideband.app"

echo
echo "================================================"
echo "  Готово! Sideband $VERSION установлен."
echo "  $TARGET_DIR/Sideband.app"
echo "================================================"
echo
echo "Чтобы обновить Sideband в будущем - запустите этот файл ещё раз."
echo
echo "Запускаю Sideband..."
open "$TARGET_DIR/Sideband.app"
