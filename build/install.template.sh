#!/bin/bash
# Rift Atlas Deck Controls (unofficial): one-file installer for Steam Deck.
#   Install or update:  bash install.sh
#   Remove:             bash install.sh --uninstall
# Needs no password and changes nothing outside your home folder.
set -euo pipefail

APP=org.chromium.Chromium
DIR="$HOME/.local/share/riftatlas-deck"
DESKTOP="$HOME/.local/share/applications/riftatlas-deck.desktop"
STEAM="$HOME/.local/share/Steam"
TEMPLATE="$STEAM/controller_base/templates/@@VDF@@"

if [ "$(id -u)" = 0 ]; then echo "Run this without sudo."; exit 1; fi

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$DESKTOP" "$TEMPLATE"
  rm -rf "$DIR"
  echo "Removed, including its saved Rift Atlas login."
  echo "Chromium was left installed. Delete the Rift Atlas entry from your Steam library by hand."
  exit 0
fi

command -v flatpak >/dev/null || { echo "flatpak was not found. This installer is for SteamOS."; exit 1; }

if ! flatpak info "$APP" >/dev/null 2>&1; then
  echo "Installing the Chromium browser (this is the slow part)..."
  flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  flatpak install --user -y flathub "$APP"
fi

echo "Installing the controls..."
mkdir -p "$DIR/extension" "$(dirname "$DESKTOP")"
@@FILES@@

cat > "$DIR/launch.sh" <<'RIFTATLAS_EOF'
#!/bin/bash
# Own profile, so it never clashes with a browser that is already open.
DIR="$HOME/.local/share/riftatlas-deck"
exec flatpak run org.chromium.Chromium \
  --user-data-dir="$DIR/profile" --load-extension="$DIR/extension" \
  --no-first-run --no-default-browser-check --password-store=basic \
  --kiosk --force-device-scale-factor="${RIFTATLAS_SCALE:-1.25}" \
  "https://play.riftatlas.com/"
RIFTATLAS_EOF
chmod +x "$DIR/launch.sh"

cat > "$DESKTOP" <<RIFTATLAS_EOF
[Desktop Entry]
Type=Application
Name=Rift Atlas
Exec="$DIR/launch.sh"
Icon=applications-games
Categories=Game;
RIFTATLAS_EOF
chmod +x "$DESKTOP"

if [ -d "$STEAM" ]; then
  mkdir -p "$(dirname "$TEMPLATE")"
  cp "$DIR/layout.vdf" "$TEMPLATE"
else
  echo "Steam folder not found, so the button layout was not installed."
fi

if [ -e "$DIR/added-to-steam" ]; then
  echo "Already added to Steam earlier, so not adding it again."
elif command -v steamos-add-to-steam >/dev/null && steamos-add-to-steam "$DESKTOP"; then
  touch "$DIR/added-to-steam"
else
  echo "Could not add it to Steam. In Steam: Games > Add a Non-Steam Game > Rift Atlas."
fi

cat <<'RIFTATLAS_EOF'

Done. Last step, once only:
  1. Restart Steam, then go back to Gaming Mode.
  2. Open Rift Atlas in your library > controller icon > current layout > Templates.
  3. Pick "@@LAYOUT_NAME@@".
RIFTATLAS_EOF
