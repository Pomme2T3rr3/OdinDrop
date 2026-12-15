#!/bin/sh
# OdinDrop - installateur Linux / macOS
# Usage :  ./install.sh
# Installe dans ~/.local/share/odindrop et cree les raccourcis.
set -e

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
APP_DIR="$HOME/.local/share/odindrop"
BIN_DIR="$HOME/.local/bin"
OS=$(uname -s)

echo "OdinDrop : installation ($OS)..."

mkdir -p "$APP_DIR" "$BIN_DIR"
cp -R "$HERE/scripts" "$APP_DIR/"
cp "$HERE/install.sh" "$APP_DIR/install.sh"
[ -f "$HERE/README.md" ] && cp "$HERE/README.md" "$APP_DIR/README.md" || true

cat > "$BIN_DIR/odindrop" <<EOF
#!/bin/sh
exec "$APP_DIR/odindrop.sh" "\$@"
EOF
chmod +x "$BIN_DIR/odindrop"
cp "$HERE/odindrop.sh" "$APP_DIR/odindrop.sh"
chmod +x "$APP_DIR/odindrop.sh"
echo "  -> commande : odindrop (dans $BIN_DIR)"

if [ "$OS" = "Darwin" ]; then
    APP="$HOME/Applications/OdinDrop.app"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$HERE/icons/odindrop.png" "$APP/Contents/Resources/icon.png" 2>/dev/null || true
    cp "$HERE/odindrop.sh" "$APP/Contents/MacOS/odindrop" 2>/dev/null || true
    chmod +x "$APP/Contents/MacOS/odindrop"
    cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OdinDrop</string>
  <key>CFBundleIdentifier</key><string>com.pomme2t3rr3.odindrop</string>
  <key>CFBundleExecutable</key><string>odindrop</string>
  <key>CFBundleVersion</key><string>0.1.0</string>
  <key>CFBundleShortVersionString</key><string>0.1.0-beta.1</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>icon.png</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
</dict>
</plist>
PLIST
    cat > "$APP/Contents/MacOS/odindrop" <<EOF
#!/bin/sh
exec "$APP_DIR/odindrop.sh" "\$@"
EOF
    chmod +x "$APP/Contents/MacOS/odindrop"
    echo "  -> OdinDrop.app dans $HOME/Applications"
else
    DESKTOP="$HOME/.local/share/applications"
    mkdir -p "$DESKTOP"
    cat > "$DESKTOP/odindrop.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=OdinDrop
Comment=Gestionnaire de ROMs pour console portable
Exec=$APP_DIR/odindrop.sh
Icon=utilities-terminal
Terminal=true
Categories=Utility;
EOF
    echo "  -> entree de menu : OdinDrop"
fi

echo
echo "Termine. Lance : odindrop"
echo "Si ~/.local/bin n'est pas dans ton PATH, ajoute-le (bash/zsh)."
