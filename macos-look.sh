#!/usr/bin/env bash
# =============================================================================
#  macos-look.sh - يحوّل ديسكتوب أوبنتو (GNOME) لشكل ماك بأمر واحد
#    bash macos-look.sh              -> تركيب
#    bash macos-look.sh --revert     -> رجوع لأوبنتو الأصلي
#    --no-gdm         سيب شاشة اللوجين زي ما هي
#    --keep-arabic    سيب لغة النظام عربي (بس الديسكتوب هيفضل معكوس زي ما هو)
#    --safe           ركّب الآمن بس (ثيم/أيقونات/كيرسور/دوك/ساعة) واسيب الشريط والتطبيقات بعدين
#    --wallpaper IMG  خلفية من عندك بدل خلفية الثيم
#  يشترط أوبنتو/جينوم 44..52 (بيتأكد قبل أي تعديل)
# =============================================================================
set -uo pipefail

STATE="$HOME/.local/state/macos-look"
SRC="$STATE/src"
LOG="$STATE/macos-look.log"
DCONF_BAK="$STATE/dconf-backup.txt"
GTK4_BAK="$STATE/gtk-4.0-backup"
WP="$HOME/.local/share/backgrounds/macos-look.png"
GTK_THEME="WhiteSur-Dark"
ICON_THEME="WhiteSur-dark"
CURSOR_THEME="WhiteSur-cursors"

GTK_REPO="https://github.com/vinceliuice/WhiteSur-gtk-theme"
ICON_REPO="https://github.com/vinceliuice/WhiteSur-icon-theme"
CURSOR_REPO="https://github.com/vinceliuice/WhiteSur-cursors"

EXTENSIONS=(
  "user-theme@gnome-shell-extensions.gcampax.github.com"
  "dash-to-dock@micxgx.gmail.com"
  "blur-my-shell@aunetx"
  "compiz-alike-magic-lamp-effect@hermes83.github.com"
  "just-perfection-desktop@just-perfection"
  "globalmenu@ShiroOSL.github.io"
  "global-menu@unmade.space"
  "appfield@adilhanney.com"
  "spotlight@nin"
)
# extensions earlier versions of this script installed that do not support GNOME 50+
DEAD_EXT=(
  "unite@hardpixel.eu"
  "search-light@icedman.github.com"
)
KEEP_ARABIC=0
SAFE_MODE=0
INSTALLED_OK=0
RISKY_EXT=(
  "globalmenu@ShiroOSL.github.io"
  "global-menu@unmade.space"
  "appfield@adilhanney.com"
)

DO_GDM=1; CUSTOM_WP=""; MODE="apply"
while [ $# -gt 0 ]; do
  case "$1" in
    --revert)    MODE="revert"; shift ;;
    --no-gdm)    DO_GDM=0; shift ;;
    --keep-arabic) KEEP_ARABIC=1; shift ;;
    --safe)      SAFE_MODE=1; shift ;;
    --wallpaper) CUSTOM_WP="${2:-}"; shift 2 ;;
    -h|--help)   sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown option: $1"; exit 2 ;;
  esac
done

WANTED=()
for _e in "${EXTENSIONS[@]}"; do
  if [ "$SAFE_MODE" = "1" ]; then
    case " ${RISKY_EXT[*]} " in *" $_e "*) continue ;; esac
  fi
  WANTED+=("$_e")
done

c_r=$'\033[0m'; c_g=$'\033[1;32m'; c_y=$'\033[1;33m'; c_e=$'\033[1;31m'; c_b=$'\033[1;34m'
say()  { printf '%s\n' "$*"; }
ok()   { printf '%s[ok]%s   %s\n'   "$c_g" "$c_r" "$*"; }
warn() { printf '%s[warn]%s %s\n'   "$c_y" "$c_r" "$*"; }
err()  { printf '%s[err]%s  %s\n'   "$c_e" "$c_r" "$*"; }
hdr()  { printf '\n%s== %s ==%s\n'  "$c_b" "$*" "$c_r"; }
die()  { err "$*"; exit 1; }

[ "$EUID" -eq 0 ] && die "Run as your normal user, not root. It asks for sudo when needed."
mkdir -p "$STATE" "$SRC"
exec > >(tee -a "$LOG") 2>&1

# ------------------------------------------------------------------ detect ---
DISTRO="unknown"; DISTRO_VER="?"; DESKTOP="unknown"; GNOME_VER=""; SESSION_TYPE="unknown"
detect() {
  [ -r /etc/os-release ] && . /etc/os-release
  DISTRO="${ID:-unknown}"; DISTRO_VER="${VERSION_ID:-?}"
  DESKTOP="${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-unknown}}"
  SESSION_TYPE="${XDG_SESSION_TYPE:-unknown}"
  command -v gnome-shell >/dev/null 2>&1 || die "gnome-shell not found - this is for Ubuntu GNOME only."
  GNOME_VER="$(gnome-shell --version 2>/dev/null | grep -oE '[0-9]+' | head -n1)"
  [ -n "$GNOME_VER" ] || die "Could not read the GNOME Shell version."
  ok "distro $DISTRO $DISTRO_VER | desktop $DESKTOP | gnome-shell $GNOME_VER | session $SESSION_TYPE"
}

gate() {
  case "$DESKTOP" in
    *GNOME*|*gnome*|*ubuntu*|*Ubuntu*) : ;;
    *) die "This session is '$DESKTOP', not GNOME. Nothing changed." ;;
  esac
  case "$DISTRO" in
    ubuntu|pop|linuxmint|zorin|elementary|debian|kali) : ;;
    *) warn "distro '$DISTRO' is not Ubuntu - continuing, but untested." ;;
  esac
  if [ "$GNOME_VER" -lt 44 ] || [ "$GNOME_VER" -gt 52 ]; then
    die "GNOME $GNOME_VER is outside the supported range 44-52. Nothing was changed."
  fi
  [ "$GNOME_VER" -lt 46 ] && warn "GNOME $GNOME_VER is old - the look will be less exact than on 24.04+."
  ok "version supported - continuing"
}

# --------------------------------------------------------------- utilities ---
need_sudo() {
  sudo -v || die "sudo is required (packages + login screen)."
  ( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) 2>/dev/null &
  SUDO_KEEPALIVE=$!
}
apt_need() {
  local p
  for p in "$@"; do
    dpkg -s "$p" >/dev/null 2>&1 && continue
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$p" >/dev/null 2>&1 \
      && ok "installed package: $p" || warn "could not install package: $p"
  done
}
clone_repo() {
  local url="$1" dir="$2"
  if [ -d "$SRC/$dir/.git" ]; then
    git -C "$SRC/$dir" pull --ff-only --quiet >/dev/null 2>&1 && ok "updated $dir" || warn "could not update $dir (using local copy)"
  else
    git clone --depth=1 --quiet "$url" "$SRC/$dir" >/dev/null 2>&1 && ok "cloned $dir" || die "git clone failed for $url"
  fi
}
gs() { gsettings set "$1" "$2" "$3" 2>/dev/null || warn "gsettings $1 $2 failed"; }
dc() { dconf write "$1" "$2" 2>/dev/null || warn "dconf $1 failed"; }

# ------------------------------------------------------------------- apply ---
backup_settings() {
  hdr "backup"
  if [ -s "$DCONF_BAK" ]; then
    ok "keeping the settings backup from the first run: $DCONF_BAK"
  else
    dconf dump / > "$DCONF_BAK" 2>/dev/null && ok "settings saved: $DCONF_BAK" || warn "dconf dump failed"
  fi
  if [ -d "$HOME/.config/gtk-4.0" ] && [ ! -d "$GTK4_BAK" ]; then
    cp -a "$HOME/.config/gtk-4.0" "$GTK4_BAK" && ok "~/.config/gtk-4.0 backed up"
  fi
  date > "$STATE/installed"
}

install_theme() {
  hdr "theme, icons, cursors"
  clone_repo "$GTK_REPO"    WhiteSur-gtk-theme
  clone_repo "$ICON_REPO"   WhiteSur-icon-theme
  clone_repo "$CURSOR_REPO" WhiteSur-cursors
  ( cd "$SRC/WhiteSur-gtk-theme" && ./install.sh -c dark -o normal -l --shell -i apple ) \
    && ok "GTK + shell theme + libadwaita override" || warn "theme installer returned an error"
  local shim="$STATE/bin"
  if ! command -v gtk-update-icon-cache >/dev/null 2>&1; then
    mkdir -p "$shim"
    printf '#!/bin/sh\nexit 0\n' > "$shim/gtk-update-icon-cache"
    chmod +x "$shim/gtk-update-icon-cache"
  fi
  ( cd "$SRC/WhiteSur-icon-theme" && PATH="$shim:$PATH" ./install.sh ) \
    && ok "icons (default blue variant, all three colour sets)" || warn "icon installer returned an error"
  ( cd "$SRC/WhiteSur-cursors" && ./install.sh ) \
    && ok "cursors" || warn "cursor installer returned an error"
}

set_ltr() {
  hdr "layout direction"
  if [ "$KEEP_ARABIC" = "1" ]; then
    warn "--keep-arabic: language untouched. GNOME mirrors the whole desktop in Arabic, so the panel and the window buttons will stay on the right."
    return
  fi
  local cur uid old
  uid=$(id -u)
  cur="$(sudo sed -n 's/^Language=//p' /var/lib/AccountsService/users/"$USER" 2>/dev/null | head -1)"
  printf '%s\n' "$cur" > "$STATE/language.bak"
  locale -a 2>/dev/null | grep -qix 'en_US.utf8' || sudo locale-gen en_US.UTF-8 >/dev/null 2>&1
  if sudo gdbus call --system --dest org.freedesktop.Accounts \
       --object-path "/org/freedesktop/Accounts/User$uid" \
       --method org.freedesktop.Accounts.User.SetLanguage 'en_US.UTF-8' >/dev/null 2>&1; then
    ok "session language -> English (US); this is what puts the panel and the window buttons on the left, the way macOS does it"
  else
    warn "could not change the session language automatically - set it in Settings > Region & Language > Language, or the desktop stays mirrored"
  fi
}

icon_coverage() {
  hdr "app icons the theme does not ship"
  local theme="$HOME/.local/share/icons/WhiteSur" d icon target n=0
  [ -d "$theme/apps/scalable" ] || { warn "icon theme folder missing - skipped"; return; }
  for d in /usr/share/applications/*.desktop "$HOME/.local/share/applications"/*.desktop; do
    [ -f "$d" ] || continue
    icon="$(sed -n 's/^Icon=//p' "$d" 2>/dev/null | head -1)"
    [ -n "$icon" ] || continue
    case "$icon" in /*) continue ;; esac
    [ -e "$theme/apps/scalable/$icon.svg" ] && continue
    [ -e "$theme/apps/scalable/$icon.png" ] && continue
    target=""
    case "$icon" in
      *[Ss]oftware*|*[Ss]tore*|snap-store*) target="softwarecenter-ubuntu" ;;
      *[Uu]sage*|*[Mm]onitor*)               target="utilities-system-monitor" ;;
      *[Ll]anguage*|*locale*|*[Ll]ocale*)    target="preferences-desktop-locale" ;;
      *[Ff]irmware*|*[Uu]pdate*)             target="system-software-update" ;;
      *[Ss]ecurity*|*[Ss]hield*)             target="preferences-security" ;;
    esac
    [ -n "$target" ] || continue
    [ -e "$theme/apps/scalable/$target.svg" ] || continue
    ln -sf "$target.svg" "$theme/apps/scalable/$icon.svg" && n=$((n+1))
  done
  command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -f -t "$theme" >/dev/null 2>&1
  [ "$n" -gt 0 ] && ok "mapped $n stock app icons onto WhiteSur equivalents" || ok "no missing app icons found"
}

install_fonts() {
  hdr "fonts"
  UI_FONT="Inter"
  local d fdir=""
  for d in "$HOME/Downloads/SFPro" "$HOME/Downloads/SF-Pro" "$HOME/Downloads/sf-pro" "$HOME/.local/share/fonts/SFPro"; do
    [ -d "$d" ] && fdir="$d" && break
  done
  [ -z "$fdir" ] && fdir="$(find "$HOME/Downloads" -maxdepth 2 -type d -iname '*SF*Pro*' 2>/dev/null | head -n1)"
  if [ -n "$fdir" ] && find "$fdir" -maxdepth 3 -type f \( -iname '*.otf' -o -iname '*.ttf' \) 2>/dev/null | grep -q .; then
    mkdir -p "$HOME/.local/share/fonts/SFPro"
    find "$fdir" -maxdepth 3 -type f \( -iname '*.otf' -o -iname '*.ttf' \) -exec cp -f {} "$HOME/.local/share/fonts/SFPro/" \;
    fc-cache -f >/dev/null 2>&1
    UI_FONT="SF Pro Display"
    ok "SF Pro installed from $fdir"
  else
    apt_need fonts-inter
    ok "using Inter (closest free match). Drop real SF Pro files in ~/Downloads/SFPro and re-run for the exact font."
  fi
}

set_wallpaper() {
  hdr "wallpaper"
  mkdir -p "$(dirname "$WP")"
  local def="$SRC/WhiteSur-gtk-theme/src/assets/gnome-shell/backgrounds/background-default.png"
  local src="$def"
  if [ -n "$CUSTOM_WP" ]; then
    if [ -f "$CUSTOM_WP" ]; then src="$CUSTOM_WP"; else warn "wallpaper '$CUSTOM_WP' not found - using the theme's"; fi
  fi
  if [ -f "$src" ]; then cp -f "$src" "$WP" && ok "wallpaper: $(basename "$src")"; else warn "wallpaper source missing"; fi
}

SYSDIR=/usr/share/gnome-shell/extensions
drop_system_copy() {
  local u="$1" d="$SYSDIR/$u"
  [ -d "$d" ] || return 0
  case "$u" in
    *ubuntu.com|*canonical.com|*rastersoft.com) warn "$u is a distro extension - left alone"; return 0 ;;
  esac
  if dpkg -S "$d" >/dev/null 2>&1; then
    warn "$u also exists system-wide and comes from a package - leaving it; it may shadow the user copy"
    return 0
  fi
  sudo rm -rf "$d" && ok "removed the system-wide copy of $u (it shadowed the user copy)"
}

install_extensions() {
  hdr "shell extensions"
  local u info url tmp="$STATE/ext"
  mkdir -p "$tmp"
  for u in "${WANTED[@]}" "${DEAD_EXT[@]}"; do drop_system_copy "$u"; done
  for u in "${DEAD_EXT[@]}"; do
    if [ -d "$HOME/.local/share/gnome-shell/extensions/$u" ]; then
      gnome-extensions disable "$u" >/dev/null 2>&1
      rm -rf "$HOME/.local/share/gnome-shell/extensions/$u"
      ok "removed $u (does not support GNOME $GNOME_VER)"
    fi
  done
  for u in "${WANTED[@]}"; do
    if [ -d "$HOME/.local/share/gnome-shell/extensions/$u" ]; then ok "present: $u"; INSTALLED_OK=1; continue; fi
    info="$(curl -fsSL -A 'Mozilla/5.0' "https://extensions.gnome.org/extension-info/?uuid=$u&shell_version=$GNOME_VER" 2>/dev/null)"
    url="$(printf '%s' "$info" | sed -n 's/.*"download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    if [ -z "$url" ]; then warn "no build of $u for GNOME $GNOME_VER - skipped"; continue; fi
    curl -fsSL -A 'Mozilla/5.0' "https://extensions.gnome.org$url" -o "$tmp/$u.zip" 2>/dev/null || { warn "download failed: $u"; continue; }
    # the extensions site serves the newest file even when it does not support this shell, so check the metadata
    if ! unzip -p "$tmp/$u.zip" metadata.json 2>/dev/null | tr -d ' \n' | grep -q "\"$GNOME_VER\""; then
      warn "$u does not support GNOME $GNOME_VER - skipped"
      continue
    fi
    if gnome-extensions install --force "$tmp/$u.zip" >/dev/null 2>&1; then ok "installed $u"; INSTALLED_OK=1; else warn "could not install $u"; fi
  done
}

compile_schemas() {
  hdr "extension schemas"
  local d n=0
  for d in "$HOME/.local/share/gnome-shell/extensions"/*/schemas; do
    [ -d "$d" ] || continue
    [ -f "$d/gschemas.compiled" ] && continue
    glib-compile-schemas "$d" >/dev/null 2>&1 && n=$((n+1))
  done
  ok "compiled $n schema sets (without this every user extension loads and then does nothing)"
}

enable_extensions() {
  hdr "enabling extensions"
  gs org.gnome.shell disable-user-extensions false
  local cur list final
  cur="$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)"
  list="$(printf '%s' "$cur" | tr -d "[]'" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' \
          | grep -v '^$' | grep -v '^@' | grep -v '^ubuntu-dock@ubuntu.com$' || true)"
  local d kept="" excl="${DEAD_EXT[*]}"
  [ "$SAFE_MODE" = "1" ] && excl="$excl ${RISKY_EXT[*]}"
  for d in $list; do
    case " $excl " in *" $d "*) continue ;; esac
    kept="$kept$d"$'\n'
  done
  if [ "$SAFE_MODE" = "1" ]; then
    for d in "${RISKY_EXT[@]}"; do gnome-extensions disable "$d" >/dev/null 2>&1; done
    ok "--safe: Apple menu, app menus and the Launchpad grid are switched off"
  fi
  list="$kept"
  final="$( { printf '%s\n' "$list"; printf '%s\n' "${WANTED[@]}"; } | sed '/^$/d' | sort -u \
          | sed "s/^/'/;s/$/'/" | paste -sd, - )"
  [ -n "$final" ] && gs org.gnome.shell enabled-extensions "[$final]"
  gnome-extensions disable ubuntu-dock@ubuntu.com >/dev/null 2>&1 && ok "Ubuntu Dock off (Dash to Dock replaces it)"
  ok "extension list written"
}

apply_look() {
  hdr "desktop settings"
  gs org.gnome.desktop.interface gtk-theme "$GTK_THEME"
  gs org.gnome.desktop.interface icon-theme "$ICON_THEME"
  gs org.gnome.desktop.interface cursor-theme "$CURSOR_THEME"
  gs org.gnome.desktop.interface color-scheme 'prefer-dark'
  dc /org/gnome/shell/extensions/user-theme/name "'$GTK_THEME'"
  gs org.gnome.desktop.wm.preferences button-layout 'close,minimize,maximize:'
  gs org.gnome.desktop.interface font-name "${UI_FONT:-Inter} 11"
  gs org.gnome.desktop.interface document-font-name "${UI_FONT:-Inter} 11"
  gs org.gnome.desktop.interface titlebar-font "${UI_FONT:-Inter} 11 Bold"
  gs org.gnome.desktop.interface clock-show-date true
  gs org.gnome.desktop.interface clock-show-weekday true
  gs org.gnome.desktop.interface clock-format '24h'
  gs org.gnome.desktop.wm.preferences action-double-click-titlebar 'toggle-maximize'
  if [ -f "$WP" ]; then
    gs org.gnome.desktop.background picture-uri "file://$WP"
    gs org.gnome.desktop.background picture-uri-dark "file://$WP"
    gs org.gnome.desktop.background picture-options 'zoom'
    gs org.gnome.desktop.screensaver picture-uri "file://$WP"
    gs org.gnome.desktop.screensaver picture-options 'zoom'
  fi
  ok "theme, icons, cursors, fonts, clock, wallpaper"

  hdr "dock (Dash to Dock)"
  local d=/org/gnome/shell/extensions/dash-to-dock
  dc $d/dock-position "'BOTTOM'";            dc $d/extend-height false
  dc $d/dock-fixed false;                    dc $d/autohide true
  dc $d/intellihide true
  dc $d/intellihide-mode "'FOCUS_APPLICATION_WINDOWS'"
  dc $d/transparency-mode "'DYNAMIC'";       dc $d/background-opacity 0.0
  dc $d/custom-theme-shrink true;            dc $d/dash-max-icon-size 48
  dc $d/icon-size-fixed false
  dc $d/magnification true;                  dc $d/magnification-mode "'DOCK'"
  dc $d/running-indicator-style "'DOTS'"
  dc $d/show-trash true;                     dc $d/show-mounts false
  dc $d/show-show-apps-button true;          dc $d/show-apps-at-top true
  dc $d/click-action "'focus-or-appspread'"; dc $d/scroll-action "'cycle-windows'"
  dc $d/show-delay 0.15;                     dc $d/require-pressure-to-show false
  ok "dock at the bottom, magnification on, shrink mode"

  hdr "top bar"
  if [ "$SAFE_MODE" = "0" ]; then
    # ShiroOSL draws the Apple/System menu; its own app menus stay off because Orbit draws those
    local g=/org/gnome/shell/extensions/globalmenu
    dc $g/show-logo-menu true
    dc $g/show-indicator false
    dc $g/logo-distro-icon "'apple'"
    dc $g/desktop-app-name "'Finder'"
    dc $g/hide-overview-button true
    dc $g/show-activities-item true
    dc $g/keep-activities-left true
    # Orbit: the focused window's own menus in the panel
    local o=/org/gnome/shell/extensions/global-menu
    dc $o/shortcut-menus-enabled true
    dc $o/enable-fallback-menu true
    dc $o/hide-app-name false
    ok "Apple menu + app menus in the panel"
  else
    warn "--safe: Apple menu and app menus skipped; the theme's Apple icon stays in the corner"
  fi
  local j=/org/gnome/shell/extensions/just-perfection
  dc $j/clock-menu-position 1
  dc $j/clock-menu-position-offset 9
  dc $j/activities-button false
  ok "clock moved to the right"

  hdr "app grid"
  dc /org/gnome/desktop/app-folders/folder-children "@as []"
  ok "app folders cleared (Utilities/System/Tweaks are gone, apps go back to the grid)"

  hdr "effects"
  dc /org/gnome/shell/extensions/compiz-alike-magic-lamp-effect/effect "'default'"
  ok "genie minimize effect"

  if command -v flatpak >/dev/null 2>&1; then
    hdr "flatpak apps"
    ( cd "$SRC/WhiteSur-gtk-theme" && ./tweaks.sh -F ) >/dev/null 2>&1 \
      && ok "theme linked into flatpak" || warn "flatpak link failed (skipped)"
  fi
}

dock_tweak() {
  hdr "dock styling"
  ( cd "$SRC/WhiteSur-gtk-theme" && ./tweaks.sh -d ) >/dev/null 2>&1 \
    && ok "Dash to Dock styled like the theme" || warn "dash-to-dock styling skipped"
}

install_gdm() {
  hdr "login screen (GDM)"
  if ! command -v gdm3 >/dev/null 2>&1 && [ ! -x /usr/sbin/gdm3 ] && ! command -v gdm >/dev/null 2>&1; then
    warn "GDM not found - skipped"; return
  fi
  if [ ! -f "$HOME/.themes/$GTK_THEME/gnome-shell/gnome-shell.css" ]; then
    warn "shell theme was not built - leaving the login screen untouched"; return
  fi
  apt_need imagemagick
  if [ -f "$WP" ]; then
    ( cd "$SRC/WhiteSur-gtk-theme" && sudo ./tweaks.sh -g -b "$WP" ) \
      && ok "login screen themed (backup kept by the theme installer)" || warn "login screen step failed - your GDM is untouched or restored by --revert"
  else
    ( cd "$SRC/WhiteSur-gtk-theme" && sudo ./tweaks.sh -g ) \
      && ok "login screen themed" || warn "login screen step failed"
  fi
}

verify() {
  hdr "check"
  local bad=0 e
  [ -d "$HOME/.themes/$GTK_THEME" ] && ok "shell/GTK theme: ~/.themes/$GTK_THEME" || { warn "theme folder missing - the build step failed"; bad=1; }
  [ -f "$HOME/.themes/$GTK_THEME/gnome-shell/gnome-shell.css" ] && ok "GNOME Shell theme file present" || { warn "no gnome-shell.css - panel will stay Ubuntu-styled"; bad=1; }
  [ -d "$HOME/.local/share/icons/$ICON_THEME" ] && ok "icons: $ICON_THEME" || { warn "icon theme missing"; bad=1; }
  [ -d "$HOME/.local/share/icons/$CURSOR_THEME" ] && ok "cursors: $CURSOR_THEME" || { warn "cursor theme missing"; bad=1; }
  [ -f "$HOME/.config/gtk-4.0/gtk.css" ] && ok "libadwaita override (Settings and GTK4 apps)" || { warn "libadwaita override missing"; bad=1; }
  for e in "${WANTED[@]}"; do
    [ -d "$HOME/.local/share/gnome-shell/extensions/$e" ] || { warn "extension missing: $e"; bad=1; }
    if [ -d "$HOME/.local/share/gnome-shell/extensions/$e/schemas" ] && [ ! -f "$HOME/.local/share/gnome-shell/extensions/$e/schemas/gschemas.compiled" ]; then
      warn "$e has no compiled schema - it would load and do nothing"; bad=1
    fi
  done
  for e in "${DEAD_EXT[@]}"; do
    [ -d "$HOME/.local/share/gnome-shell/extensions/$e" ] && { warn "old extension still installed: $e"; bad=1; }
  done
  local bl
  bl="$(gsettings get org.gnome.desktop.wm.preferences button-layout 2>/dev/null | sed "s/'//g")"
  [ "$bl" = "close,minimize,maximize:" ] \
    && ok "window buttons: close/minimise/maximise on the start side" || warn "button-layout not set"
  local cur_gtk
  cur_gtk="$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null)"
  cur_gtk="${cur_gtk//\'/}"; cur_gtk="${cur_gtk//\"/}"
  [ "$cur_gtk" = "$GTK_THEME" ] && ok "gtk-theme set" || warn "gtk-theme not set"
  [ "$bad" = "0" ] && ok "everything this script can check from the terminal is in place" \
    || warn "some pieces failed - see the warnings above and $LOG"
}

log_enabled() {
  hdr "enabled extensions"
  local cur
  cur="$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)"
  say "$cur"
  printf '%s\n' "$cur" > "$STATE/enabled-extensions.txt" 2>/dev/null \
    && ok "saved to $STATE/enabled-extensions.txt (so a crash can be traced to one of them)"
}

clear_safe_mode() {
  local f="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/gnome-shell-disable-extensions"
  [ -e "$f" ] || return 0
  if [ "$INSTALLED_OK" = "1" ]; then
    rm -f "$f" && ok "cleared GNOME's safe-mode flag, which an earlier shell crash had set"
  else
    warn "GNOME is in safe mode ($f) and this run installed nothing - leaving the flag alone"
  fi
}

summary() {
  hdr "done"
  say "1) Log out and back in (or reboot). Extensions only load on a new session, and the language change lands at login too."
  say "2) The desktop language is now English (US). That is what keeps everything left-to-right the way macOS is; Arabic text and your Arabic keyboard still work. --revert puts the language back."
  say "3) First login takes a few seconds while the shell builds its cache."
  say "4) Undo anytime:  bash $0 --revert"
  say "5) If the login screen ever fails to appear, press Ctrl+Alt+F3, log in there, and run that same --revert command."
  say "6) If one thing still looks wrong after login, this shows the shell's own errors:"
  say "   journalctl -f -o cat /usr/bin/gnome-shell   (then reproduce it)"
  if [ "$SAFE_MODE" = "1" ]; then
    say "6) This was a --safe run: the Apple menu, the app menus and the Launchpad grid are off. Add them one at a time later with a normal run."
  fi
  say "log: $LOG"
}

# ------------------------------------------------------------------ revert ---
do_revert() {
  hdr "revert to stock Ubuntu"
  local u old
  for u in "${EXTENSIONS[@]}" "${DEAD_EXT[@]}"; do
    gnome-extensions disable "$u" >/dev/null 2>&1
    rm -rf "$HOME/.local/share/gnome-shell/extensions/$u"
    drop_system_copy "$u"
  done
  ok "extensions removed"

  if [ -d "$SRC/WhiteSur-gtk-theme" ]; then
    ( cd "$SRC/WhiteSur-gtk-theme" && ./install.sh -r ) >/dev/null 2>&1 && ok "GTK/shell theme removed" || warn "theme removal returned an error"
    ( cd "$SRC/WhiteSur-gtk-theme" && ./tweaks.sh -F -r ) >/dev/null 2>&1
    if command -v gdm3 >/dev/null 2>&1 || [ -x /usr/sbin/gdm3 ] || command -v gdm >/dev/null 2>&1; then
      ( cd "$SRC/WhiteSur-gtk-theme" && sudo ./tweaks.sh -g -r ) >/dev/null 2>&1 \
        && ok "login screen restored" \
        || warn "login screen restore needs: cd $SRC/WhiteSur-gtk-theme && sudo ./tweaks.sh -g -r"
    fi
  fi
  if [ -d "$SRC/WhiteSur-icon-theme" ]; then
    ( cd "$SRC/WhiteSur-icon-theme" && ./install.sh -r ) >/dev/null 2>&1 && ok "icons removed" || warn "icon removal returned an error"
  fi
  rm -rf "$HOME/.local/share/icons/WhiteSur-cursors" && ok "cursors removed"

  if [ -d "$GTK4_BAK" ]; then
    rm -rf "$HOME/.config/gtk-4.0"; cp -a "$GTK4_BAK" "$HOME/.config/gtk-4.0" && ok "~/.config/gtk-4.0 restored"
  else
    rm -rf "$HOME/.config/gtk-4.0"
  fi
  rm -f "$WP" && ok "wallpaper copy removed"

  if [ -s "$DCONF_BAK" ]; then
    dconf load / < "$DCONF_BAK" && ok "all desktop settings restored from backup"
  else
    warn "no settings backup found - resetting the few keys this script touches"
    gs org.gnome.desktop.interface gtk-theme 'Yaru-dark'
    gs org.gnome.desktop.interface icon-theme 'Yaru'
    gs org.gnome.desktop.interface cursor-theme 'Yaru'
    gs org.gnome.desktop.wm.preferences button-layout ':minimize,maximize,close'
    gs org.gnome.shell.extensions.user-theme name ''
  fi
  if [ -f "$STATE/language.bak" ]; then
    old="$(cat "$STATE/language.bak")"
    sudo gdbus call --system --dest org.freedesktop.Accounts \
      --object-path "/org/freedesktop/Accounts/User$(id -u)" \
      --method org.freedesktop.Accounts.User.SetLanguage "${old:-}" >/dev/null 2>&1 \
      && ok "session language restored${old:+ to $old}" || warn "restore the language in Settings > Region & Language"
  fi
  gs org.gnome.shell disable-user-extensions false
  gnome-extensions enable ubuntu-dock@ubuntu.com >/dev/null 2>&1 && ok "Ubuntu Dock back on"

  hdr "revert done"
  say "Log out and back in. Inter font stays installed (harmless); remove with:"
  say "  sudo apt remove fonts-inter"
}

# -------------------------------------------------------------------- main ---
detect
gate
if [ "$MODE" = "revert" ]; then
  need_sudo
  do_revert
  exit 0
fi

need_sudo
backup_settings
hdr "packages"
apt_need git curl unzip sassc libglib2.0-dev-bin dconf-cli gnome-shell-extension-prefs imagemagick libgtk-3-bin
set_ltr
install_theme
icon_coverage
install_fonts
set_wallpaper
install_extensions
compile_schemas
dock_tweak
enable_extensions
apply_look
[ "$DO_GDM" = "1" ] && install_gdm
verify
log_enabled
clear_safe_mode
summary
