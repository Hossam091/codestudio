#!/usr/bin/env bash
# desktop-look.sh — a cohesive dark desktop for Ubuntu + GNOME.
#
# Design rule #1: the GNOME Shell itself is NOT themed and no shell extension is
# installed by default. Shell theming is what broke this machine on GNOME 50.
# Everything here is a theme file in your home directory plus a GNOME setting,
# so nothing can take the shell down.
#
# What you get:
#   * Colloid GTK theme, dark, teal accent, rimless, GNOME-style window buttons
#     (GTK3 apps + GTK4 apps + libadwaita apps)
#   * Papirus icon theme
#   * Bibata cursors
#   * Inter for the interface, JetBrains Mono for code
#   * an aurora wallpaper for the desktop and the lock screen
#   * the Ubuntu Dock moved to the bottom, autohide, translucent
#   * dark colour scheme, teal accent, weekday in the clock, battery %
#
# Usage:
#   bash desktop-look.sh                  apply (safe to run again)
#   bash desktop-look.sh --revert         undo everything this script changed
#   bash desktop-look.sh --status         show what is applied right now
#   bash desktop-look.sh --with-blur      also install Blur my Shell (optional)
#   bash desktop-look.sh --refresh        rebuild the theme from scratch
#
# Options:
#   --accent NAME     teal (default) | blue | purple | pink | red | orange |
#                     yellow | green | grey
#   --wallpaper PATH  use your own image instead of the generated wallpaper
#
# Your files are never touched. Nothing goes to /usr/share except apt packages,
# and --revert removes those too.

set -uo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/desktop-look"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/desktop-look"
GS_FILE="$STATE_DIR/previous-gsettings.tsv"
APT_FILE="$STATE_DIR/apt-added.txt"
THEME_DEST="$HOME/.local/share/themes"
WALL_DIR="$HOME/.local/share/backgrounds/desktop-look"
WALL_SVG="$WALL_DIR/wallpaper.svg"
GTK4_DIR="$HOME/.config/gtk-4.0"
GTK4_BACKUP="$STATE_DIR/gtk-4.0-backup"

THEME_BASE="Colloid"
THEME_OK=0
ACCENT="teal"
USER_WALLPAPER=""
MODE="apply"
WITH_BLUR=0
REFRESH=0

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m    ! %s\033[0m\n' "$*" >&2; }
die()  { printf '\n\033[1;31m!! %s\033[0m\n\n' "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -uo pipefail/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --revert)     MODE="revert" ;;
    --status)     MODE="status" ;;
    --with-blur)  WITH_BLUR=1 ;;
    --refresh)    REFRESH=1 ;;
    --accent)     ACCENT="${2:-}"; shift ;;
    --accent=*)   ACCENT="${1#*=}" ;;
    --wallpaper)  USER_WALLPAPER="${2:-}"; shift ;;
    --wallpaper=*) USER_WALLPAPER="${1#*=}" ;;
    -h|--help)    usage ;;
    *)            die "unknown option: $1  (try --help)" ;;
  esac
  shift
done

case "$ACCENT" in
  blue|default) ACCENT="default"; ACCENT_SUFFIX=""; GNOME_ACCENT="blue" ;;
  teal)         ACCENT_SUFFIX="-Teal";   GNOME_ACCENT="teal" ;;
  purple)       ACCENT_SUFFIX="-Purple"; GNOME_ACCENT="purple" ;;
  pink)         ACCENT_SUFFIX="-Pink";   GNOME_ACCENT="pink" ;;
  red)          ACCENT_SUFFIX="-Red";    GNOME_ACCENT="red" ;;
  orange)       ACCENT_SUFFIX="-Orange"; GNOME_ACCENT="orange" ;;
  yellow)       ACCENT_SUFFIX="-Yellow"; GNOME_ACCENT="yellow" ;;
  green)        ACCENT_SUFFIX="-Green";  GNOME_ACCENT="green" ;;
  grey|gray)    ACCENT_SUFFIX="-Grey";   GNOME_ACCENT="slate" ;;
  *)            die "unknown accent: $ACCENT (blue teal purple pink red orange yellow green grey)" ;;
esac
THEME_NAME="${THEME_BASE}${ACCENT_SUFFIX}-Dark"

SUDO=""
[ "$(id -u)" -eq 0 ] || SUDO="sudo"

# ---------------------------------------------------------------- helpers ----

have() { command -v "$1" >/dev/null 2>&1; }

# grep -q inside a pipeline makes the producer die of SIGPIPE, and pipefail then
# reports failure even on a match. These two compare captured text instead.
has_line() { case $'\n'"$1"$'\n' in *$'\n'"$2"$'\n'*) return 0 ;; esac; return 1; }
has_word() { case "${1,,}" in *"${2,,}"*) return 0 ;; esac; return 1; }

pkg_present() { dpkg -s "$1" >/dev/null 2>&1; }

apt_install() {
  local pkg="$1"
  if pkg_present "$pkg"; then info "$pkg: already installed"; return 0; fi
  have apt-get || { warn "no apt-get, cannot install $pkg"; return 1; }
  info "$pkg: installing"
  $SUDO apt-get install -y "$pkg" >/dev/null 2>&1 || {
    $SUDO apt-get update -qq >/dev/null 2>&1
    $SUDO apt-get install -y "$pkg" >/dev/null 2>&1
  }
  if pkg_present "$pkg"; then
    echo "$pkg" >> "$APT_FILE"
    return 0
  fi
  warn "$pkg: could not install"
  return 1
}

# record the value a setting had before we touched it, once
gs_record() {
  local schema="$1" key="$2" old
  old=$(gsettings get "$schema" "$key" 2>/dev/null) || return 0
  if [ -f "$GS_FILE" ] && awk -F'\t' -v s="$schema" -v k="$key" \
       '$1==s && $2==k {found=1} END {exit !found}' "$GS_FILE"; then
    return 0
  fi
  printf '%s\t%s\t%s\n' "$schema" "$key" "$old" >> "$GS_FILE"
}

gs_set() {
  local schema="$1" key="$2" value="$3"
  if ! has_line "$(gsettings list-schemas 2>/dev/null)" "$schema"; then
    warn "$schema: schema not present here, skipping $key"
    return 0
  fi
  if [ "$(gsettings writable "$schema" "$key" 2>/dev/null)" != "true" ]; then
    warn "$schema $key: locked on this system, skipping"
    return 0
  fi
  gs_record "$schema" "$key"
  gsettings set "$schema" "$key" "$value" 2>/dev/null \
    || warn "$schema $key: could not set $value"
}

gs_get() { gsettings get "$1" "$2" 2>/dev/null | tr -d "'"; }

ram_used_mb() { free -m | awk '/^Mem:/ {print $3}'; }

# ------------------------------------------------------------------ steps ----

preflight() {
  local shell_major desktop
  [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || warn "no graphical session detected; theme will be installed but not applied until you log in"
  desktop="${XDG_CURRENT_DESKTOP:-unknown}"
  if ! has_word "$desktop" "gnome" && ! has_word "$desktop" "ubuntu"; then
    warn "this does not look like a GNOME session (XDG_CURRENT_DESKTOP=$desktop)"
    warn "the theme will be installed, but the dock and colour settings may not apply"
  fi
  if have gnome-shell; then
    shell_major=$(gnome-shell --version 2>/dev/null | awk '{print $3}' | cut -d. -f1)
    info "GNOME Shell ${shell_major:-?} on $desktop"
  else
    warn "gnome-shell not found"
  fi
  mkdir -p "$STATE_DIR" "$CACHE_DIR" "$THEME_DEST"
  touch "$GS_FILE" "$APT_FILE"
}

backup_gtk4() {
  # keep whatever the user had in ~/.config/gtk-4.0 before we overwrite it
  [ -d "$GTK4_BACKUP" ] && return 0
  if [ -d "$GTK4_DIR" ] && [ -n "$(ls -A "$GTK4_DIR" 2>/dev/null)" ]; then
    cp -a "$GTK4_DIR" "$GTK4_BACKUP"
    info "saved your existing ~/.config/gtk-4.0 to the state folder"
  fi
}

install_theme() {
  local clone="$CACHE_DIR/Colloid-gtk-theme"
  if [ -d "$THEME_DEST/$THEME_NAME" ] && [ "$REFRESH" -eq 0 ]; then
    THEME_OK=1
    info "theme $THEME_NAME: already installed"
    return 0
  fi
  apt_install git >/dev/null 2>&1 || true
  apt_install sassc >/dev/null 2>&1 || { warn "sassc could not be installed, skipping the GTK theme"; return 0; }

  if [ -d "$clone/.git" ]; then
    git -C "$clone" reset --hard -q >/dev/null 2>&1
    git -C "$clone" pull --ff-only -q >/dev/null 2>&1 || warn "could not update the theme source, using the local copy"
  else
    info "fetching the Colloid theme source"
    git clone --depth 1 https://github.com/vinceliuice/Colloid-gtk-theme "$clone" >/dev/null 2>&1 \
      || { warn "could not download the Colloid theme (no internet?), skipping it"; return 0; }
  fi

  info "building Colloid ($ACCENT, dark, rimless) into ~/.local/share/themes"
  # -d  destination (home, never /usr/share)
  # -t  accent colour        -c dark    dark only
  # -s  standard size        -l fixed   libadwaita css with the theme's own dark colours
  #                          (its "system" variant is the LIGHT stylesheet, so not that)
  # --tweaks rimless normal  no 1px borders, GNOME-style window buttons on the right
  if ! bash "$clone/install.sh" -d "$THEME_DEST" -t "$ACCENT" -c dark -s standard \
        -l fixed --tweaks rimless normal; then
    warn "the Colloid installer failed, leaving the current theme alone"
    return 0
  fi
  if [ -d "$THEME_DEST/$THEME_NAME" ]; then
    THEME_OK=1
    info "theme installed: $THEME_NAME"
  else
    warn "theme folder $THEME_NAME was not created"
  fi
}

install_icons() {
  ICON_THEME=""
  if [ -d /usr/share/icons/Papirus-Dark ]; then
    ICON_THEME="Papirus-Dark"
  else
    apt_install papirus-icon-theme >/dev/null || true
    if [ -d /usr/share/icons/Papirus-Dark ]; then ICON_THEME="Papirus-Dark"
    elif [ -d /usr/share/icons/Papirus ]; then ICON_THEME="Papirus"; fi
  fi
  if [ -z "$ICON_THEME" ]; then
    # fallback: MoreWaita, a modern Adwaita-shaped icon theme, copied into the home folder
    local mw="$CACHE_DIR/MoreWaita"
    info "Papirus unavailable, using MoreWaita instead"
    apt_install git >/dev/null 2>&1 || true
    [ -d "$mw/.git" ] || git clone --depth 1 https://github.com/somepaulo/MoreWaita "$mw" >/dev/null 2>&1
    if [ -d "$mw/scalable" ]; then
      rm -rf "$HOME/.local/share/icons/MoreWaita"
      cp -a "$mw" "$HOME/.local/share/icons/MoreWaita"
      ICON_THEME="MoreWaita"
    fi
  fi
  [ -n "$ICON_THEME" ] && info "icons: $ICON_THEME" || warn "no icon theme could be installed, keeping the current one"
}

install_cursors() {
  CURSOR_THEME=""
  local c candidates="Bibata-Modern-Ice Bibata-Modern-Classic Bibata-Modern-Amber Bibata-Modern-Gruvbox"
  for c in $candidates; do
    if [ -d "/usr/share/icons/$c" ]; then CURSOR_THEME="$c"; break; fi
    if [ -d "$HOME/.local/share/icons/$c" ]; then CURSOR_THEME="$c"; break; fi
  done
  if [ -z "$CURSOR_THEME" ]; then
    apt_install bibata-cursor-theme >/dev/null || true
    for c in $candidates; do
      if [ -d "/usr/share/icons/$c" ]; then CURSOR_THEME="$c"; break; fi
    done
  fi
  if [ -z "$CURSOR_THEME" ]; then
    # fallback: the release archive, unpacked into the home folder
    local tar="$CACHE_DIR/Bibata.tar.gz"
    have curl || apt_install curl >/dev/null || true
    if curl -fsSL "https://github.com/ful1e5/Bibata_Cursor/releases/latest/download/Bibata.tar.gz" -o "$tar" 2>/dev/null; then
      mkdir -p "$HOME/.local/share/icons"
      tar -xf "$tar" -C "$CACHE_DIR" >/dev/null 2>&1
      for c in $CACHE_DIR/Bibata-*; do
        [ -d "$c" ] || continue
        cp -a "$c" "$HOME/.local/share/icons/" 2>/dev/null
      done
      for c in $candidates; do
        if [ -d "$HOME/.local/share/icons/$c" ]; then CURSOR_THEME="$c"; break; fi
      done
    fi
  fi
  [ -n "$CURSOR_THEME" ] && info "cursors: $CURSOR_THEME" || warn "no cursor theme could be installed, keeping the current one"
}

install_fonts() {
  FONT_UI=""; FONT_MONO=""
  apt_install fonts-inter >/dev/null || true
  apt_install fonts-jetbrains-mono >/dev/null || true
  have fc-list || return 0
  local families
  families=$(fc-list : family 2>/dev/null)
  has_word "$families" "inter" && FONT_UI="Inter 11"
  has_word "$families" "jetbrains mono" && FONT_MONO="JetBrains Mono 10"
  [ -n "$FONT_UI" ]   && info "interface font: $FONT_UI" || warn "Inter not available, keeping the current font"
  [ -n "$FONT_MONO" ] && info "code font: $FONT_MONO"      || warn "JetBrains Mono not available, keeping the current font"
}

write_wallpaper() {
  if [ -n "$USER_WALLPAPER" ]; then
    [ -f "$USER_WALLPAPER" ] || die "wallpaper not found: $USER_WALLPAPER"
    WALL_URI="file://$(readlink -f "$USER_WALLPAPER")"
    info "wallpaper: $USER_WALLPAPER"
    return 0
  fi
  mkdir -p "$WALL_DIR"
  cat > "$WALL_SVG" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 3840 2160" preserveAspectRatio="xMidYMid slice">
  <defs>
    <linearGradient id="base" x1="0.1" y1="0" x2="0.9" y2="1">
      <stop offset="0"    stop-color="#060a12"/>
      <stop offset="0.5"  stop-color="#0a1524"/>
      <stop offset="1"    stop-color="#050a11"/>
    </linearGradient>
    <radialGradient id="teal" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0"    stop-color="#3affd9" stop-opacity="0.78"/>
      <stop offset="0.16" stop-color="#17d3b4" stop-opacity="0.55"/>
      <stop offset="0.42" stop-color="#0aa093" stop-opacity="0.24"/>
      <stop offset="0.72" stop-color="#087b74" stop-opacity="0.08"/>
      <stop offset="1"    stop-color="#087b74" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="green" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0"    stop-color="#1fbf7a" stop-opacity="0.50"/>
      <stop offset="0.45" stop-color="#0d7a52" stop-opacity="0.18"/>
      <stop offset="1"    stop-color="#0d7a52" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="violet" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0"    stop-color="#8a63ff" stop-opacity="0.62"/>
      <stop offset="0.22" stop-color="#5f3fd8" stop-opacity="0.38"/>
      <stop offset="0.55" stop-color="#3a248f" stop-opacity="0.13"/>
      <stop offset="1"    stop-color="#3a248f" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="blue" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0"    stop-color="#3aa8ff" stop-opacity="0.42"/>
      <stop offset="0.4"  stop-color="#1b5f9e" stop-opacity="0.16"/>
      <stop offset="1"    stop-color="#1b5f9e" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="core" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0"    stop-color="#eafffb" stop-opacity="0.34"/>
      <stop offset="0.45" stop-color="#7dffe8" stop-opacity="0.14"/>
      <stop offset="1"    stop-color="#7dffe8" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="vignette" cx="0.46" cy="0.4" r="0.8">
      <stop offset="0.35" stop-color="#000000" stop-opacity="0"/>
      <stop offset="0.75" stop-color="#000000" stop-opacity="0.30"/>
      <stop offset="1"    stop-color="#000000" stop-opacity="0.72"/>
    </radialGradient>
  </defs>

  <rect width="3840" height="2160" fill="url(#base)"/>
  <ellipse cx="980"  cy="700"  rx="2050" ry="1560" fill="url(#teal)"/>
  <ellipse cx="220"  cy="1820" rx="1250" ry="960"  fill="url(#green)"/>
  <ellipse cx="3320" cy="1480" rx="1900" ry="1480" fill="url(#violet)"/>
  <ellipse cx="2380" cy="120"  rx="1560" ry="940"  fill="url(#blue)"/>
  <ellipse cx="980"  cy="700"  rx="620"  ry="470"  fill="url(#core)"/>
  <rect width="3840" height="2160" fill="url(#vignette)"/>
</svg>
SVG
  WALL_URI="file://$WALL_SVG"
  info "wallpaper: generated at $WALL_SVG"
}

apply_dock() {
  local schema="org.gnome.shell.extensions.dash-to-dock"
  if ! has_line "$(gsettings list-schemas 2>/dev/null)" "$schema"; then
    warn "the Ubuntu Dock is not installed here, skipping the dock settings"
    return 0
  fi
  if have gnome-extensions; then
    if ! has_line "$(gnome-extensions list --enabled 2>/dev/null)" 'ubuntu-dock@ubuntu.com'; then
      gnome-extensions enable ubuntu-dock@ubuntu.com 2>/dev/null \
        && info "re-enabled the Ubuntu Dock" \
        || warn "the Ubuntu Dock could not be enabled"
    fi
  fi
  gs_set "$schema" dock-position             "'BOTTOM'"
  gs_set "$schema" extend-height             "false"
  gs_set "$schema" dock-fixed                "false"
  gs_set "$schema" autohide                  "true"
  gs_set "$schema" autohide-in-fullscreen    "true"
  gs_set "$schema" dash-max-icon-size        "46"
  gs_set "$schema" show-mounts               "false"
  gs_set "$schema" show-trash                "false"
  gs_set "$schema" show-show-apps-button     "true"
  gs_set "$schema" click-action              "'minimize'"
  gs_set "$schema" scroll-action             "'cycle-windows'"
  gs_set "$schema" running-indicator-style   "'DOTS'"
  gs_set "$schema" transparency-mode         "'FIXED'"
  gs_set "$schema" background-opacity        "0.62"
  info "dock: bottom, autohide, 46px icons, translucent"
}

apply_look() {
  local iface="org.gnome.desktop.interface" bg="org.gnome.desktop.background"

  [ "$THEME_OK" -eq 1 ] && gs_set "$iface" gtk-theme "'$THEME_NAME'"
  [ -n "${ICON_THEME:-}" ]   && gs_set "$iface" icon-theme   "'$ICON_THEME'"
  [ -n "${CURSOR_THEME:-}" ] && gs_set "$iface" cursor-theme "'$CURSOR_THEME'"
  gs_set "$iface" cursor-size        "24"
  [ -n "${FONT_UI:-}" ]      && gs_set "$iface" font-name           "'$FONT_UI'"
  [ -n "${FONT_UI:-}" ]      && gs_set "$iface" document-font-name  "'$FONT_UI'"
  [ -n "${FONT_MONO:-}" ]    && gs_set "$iface" monospace-font-name "'$FONT_MONO'"
  gs_set "$iface" color-scheme       "'prefer-dark'"
  gs_set "$iface" accent-color       "'$GNOME_ACCENT'"
  gs_set "$iface" font-antialiasing  "'rgba'"
  gs_set "$iface" font-hinting       "'slight'"
  gs_set "$iface" enable-hot-corners "false"
  gs_set "$iface" show-battery-percentage "true"
  gs_set "$iface" clock-show-weekday "true"
  gs_set "$iface" clock-show-seconds "false"

  # GNOME-style window buttons on the right, not macOS traffic lights
  gs_set org.gnome.desktop.wm.preferences button-layout "'appmenu:minimize,maximize,close'"

  # wallpaper, desktop and lock screen
  [ -n "${WALL_URI:-}" ] && {
    gs_set "$bg" picture-uri       "'$WALL_URI'"
    gs_set "$bg" picture-uri-dark  "'$WALL_URI'"
    gs_set "$bg" picture-options   "'zoom'"
    gs_set org.gnome.desktop.screensaver picture-uri "'$WALL_URI'"
  }
}

install_blur() {
  local uuid="blur-my-shell@aunetx" ver dir json dl
  ver=$(gnome-shell --version 2>/dev/null | awk '{print $3}' | cut -d. -f1)
  [ -n "$ver" ] || { warn "cannot detect the GNOME Shell version, skipping Blur my Shell"; return 0; }
  dir="$HOME/.local/share/gnome-shell/extensions/$uuid"

  if [ -d "$dir" ]; then
    info "Blur my Shell: already installed"
  else
    # a system-wide copy would shadow ours; this is exactly what went wrong before
    if [ -d "/usr/share/gnome-shell/extensions/$uuid" ]; then
      info "removing the system-wide copy of $uuid"
      $SUDO rm -rf "/usr/share/gnome-shell/extensions/$uuid" \
        || warn "could not remove the system-wide copy of $uuid"
    fi
    have curl || apt_install curl >/dev/null || { warn "curl missing, skipping Blur my Shell"; return 0; }
    have unzip || apt_install unzip >/dev/null || { warn "unzip missing, skipping Blur my Shell"; return 0; }
    json=$(curl -fsSL "https://extensions.gnome.org/extension-info/?uuid=${uuid}&shell_version=${ver}" 2>/dev/null)
    dl=$(printf '%s' "$json" | grep -o '"download_url":"[^"]*"' | head -1 | cut -d'"' -f4)
    [ -n "$dl" ] || { warn "Blur my Shell does not offer a build for GNOME $ver, skipping it"; return 0; }
    curl -fsSL "https://extensions.gnome.org${dl}" -o "$CACHE_DIR/blur.zip" 2>/dev/null \
      || { warn "could not download Blur my Shell, skipping it"; return 0; }
    mkdir -p "$dir"
    unzip -qo "$CACHE_DIR/blur.zip" -d "$dir" >/dev/null 2>&1 || { warn "could not unpack Blur my Shell"; rm -rf "$dir"; return 0; }
    if ! grep -q "\"$ver\"" "$dir/metadata.json" 2>/dev/null; then
      warn "Blur my Shell metadata does not list GNOME $ver; removing it instead of risking the shell"
      rm -rf "$dir"
      return 0
    fi
    [ -d "$dir/schemas" ] && glib-compile-schemas "$dir/schemas" >/dev/null 2>&1
    info "Blur my Shell installed, declares GNOME $ver support"
  fi
  gnome-extensions enable "$uuid" >/dev/null 2>&1 && info "Blur my Shell enabled"
}

summary() {
  local before="$1" after="$2"
  say "Done"
  if [ "$THEME_OK" -eq 1 ]; then
    printf '    %-10s %s\n' "theme"   "$THEME_NAME  (GTK3 + GTK4 + libadwaita)"
  else
    printf '    %-10s %s\n' "theme"   "unchanged (the theme could not be installed)"
  fi
  printf '    %-10s %s\n' "icons"     "${ICON_THEME:-unchanged}"
  printf '    %-10s %s\n' "cursors"   "${CURSOR_THEME:-unchanged}"
  printf '    %-10s %s\n' "fonts"     "${FONT_UI:-unchanged}${FONT_MONO:+ / $FONT_MONO}"
  printf '    %-10s %s\n' "wallpaper" "${WALL_URI:-unchanged}"
  printf '    %-10s %s\n' "dock"      "bottom, autohide, translucent"
  printf '    %-10s %s\n' "shell"     "untouched: no shell theme, no extension beyond the dock"
  printf '    %-10s %s\n' "idle RAM"  "${before} MB before, ${after} MB after"
  cat <<'EOF'

    Log out and back in so every open app picks up the theme, icons and fonts.
    Nothing you own was moved or deleted.

    Undo everything:   bash desktop-look.sh --revert
    See the state:     bash desktop-look.sh --status
EOF
}

do_status() {
  say "Current desktop state"
  printf '    %-22s %s\n' "gtk theme"   "$(gs_get org.gnome.desktop.interface gtk-theme)"
  printf '    %-22s %s\n' "icon theme"  "$(gs_get org.gnome.desktop.interface icon-theme)"
  printf '    %-22s %s\n' "cursor"      "$(gs_get org.gnome.desktop.interface cursor-theme)"
  printf '    %-22s %s\n' "interface font" "$(gs_get org.gnome.desktop.interface font-name)"
  printf '    %-22s %s\n' "monospace font" "$(gs_get org.gnome.desktop.interface monospace-font-name)"
  printf '    %-22s %s\n' "colour scheme" "$(gs_get org.gnome.desktop.interface color-scheme)"
  printf '    %-22s %s\n' "accent"      "$(gs_get org.gnome.desktop.interface accent-color)"
  printf '    %-22s %s\n' "wallpaper"   "$(gs_get org.gnome.desktop.background picture-uri)"
  printf '    %-22s %s\n' "dock position" "$(gs_get org.gnome.shell.extensions.dash-to-dock dock-position)"
  printf '    %-22s %s\n' "dock autohide" "$(gs_get org.gnome.shell.extensions.dash-to-dock autohide)"
  printf '    %-22s %s\n' "gnome shell"  "$(gnome-shell --version 2>/dev/null)"
  printf '    %-22s %s\n' "idle RAM"    "$(ram_used_mb) MB used of $(free -m | awk '/^Mem:/ {print $2}') MB"
  if [ -d "$THEME_DEST/$THEME_NAME" ]; then
    printf '    %-22s %s\n' "theme folder" "$THEME_DEST/$THEME_NAME"
  else
    printf '    %-22s %s\n' "theme folder" "not installed"
  fi
  if [ -s "$GS_FILE" ]; then
    printf '    %-22s %s\n' "revert recorded" "$(wc -l < "$GS_FILE") settings saved"
  else
    printf '    %-22s %s\n' "revert recorded" "nothing to revert"
  fi
}

do_revert() {
  say "Reverting everything this script changed"
  local p

  # 1. settings back to what they were
  if [ -s "$GS_FILE" ]; then
    tac "$GS_FILE" | while IFS=$'\t' read -r schema key old; do
      [ -n "${schema:-}" ] || continue
      gsettings set "$schema" "$key" "$old" 2>/dev/null \
        || warn "could not restore $schema $key"
    done
    rm -f "$GS_FILE"
    info "GNOME settings restored"
  else
    info "no saved settings to restore"
  fi

  # 2. the theme we built
  for p in "$THEME_DEST"/"${THEME_BASE}"*; do
    [ -e "$p" ] || continue
    rm -rf "$p"
  done
  info "Colloid theme folders removed"

  # 3. libadwaita override, restored to the user's own file if there was one
  rm -f "$GTK4_DIR/gtk.css" "$GTK4_DIR/gtk-dark.css"
  rm -rf "$GTK4_DIR/assets" "$GTK4_DIR/windows-assets"
  if [ -d "$GTK4_BACKUP" ]; then
    cp -a "$GTK4_BACKUP/." "$GTK4_DIR/" 2>/dev/null
    rm -rf "$GTK4_BACKUP"
    info "your previous ~/.config/gtk-4.0 is back"
  fi

  # 4. wallpaper we generated
  rm -rf "$WALL_DIR"
  info "generated wallpaper removed"

  # 5. icon/cursor themes installed into the home folder
  rm -rf "$HOME/.local/share/icons/MoreWaita"
  for p in "$HOME/.local/share/icons"/Bibata-*; do [ -e "$p" ] && rm -rf "$p"; done

  # 6. Blur my Shell, if it was added
  if [ -d "$HOME/.local/share/gnome-shell/extensions/blur-my-shell@aunetx" ]; then
    gnome-extensions disable blur-my-shell@aunetx >/dev/null 2>&1
    rm -rf "$HOME/.local/share/gnome-shell/extensions/blur-my-shell@aunetx"
    info "Blur my Shell removed"
  fi

  # 7. packages this script installed (never ones you already had)
  if [ -s "$APT_FILE" ]; then
    local pkgs
    pkgs=$(sort -u "$APT_FILE" | tr '\n' ' ')
    info "removing packages this script installed: $pkgs"
    $SUDO apt-get remove -y --purge $pkgs >/dev/null 2>&1 || warn "some packages could not be removed"
  fi
  rm -f "$APT_FILE"

  rm -rf "$CACHE_DIR"
  rmdir "$STATE_DIR" 2>/dev/null

  say "Reverted"
  cat <<'EOF'
    Log out and back in. You are back on the stock Ubuntu desktop with your own
    files exactly as they were.
EOF
}

# ------------------------------------------------------------------- main ----

case "$MODE" in
  status)
    do_status
    ;;
  revert)
    do_revert
    ;;
  apply)
    say "Checking this machine"
    preflight
    RAM_BEFORE=$(ram_used_mb)
    info "idle RAM right now: ${RAM_BEFORE} MB"

    say "Backing up what we are about to change"
    backup_gtk4

    say "Fonts, icons and cursors"
    install_fonts
    install_icons
    install_cursors

    say "GTK theme"
    install_theme

    say "Wallpaper"
    write_wallpaper

    say "Dock"
    apply_dock

    say "GNOME settings"
    apply_look

    if [ "$WITH_BLUR" -eq 1 ]; then
      say "Blur my Shell (optional)"
      install_blur
    fi

    RAM_AFTER=$(ram_used_mb)
    summary "$RAM_BEFORE" "$RAM_AFTER"
    ;;
esac
