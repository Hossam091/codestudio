#!/usr/bin/env bash
# plasma-look.sh — a KDE Plasma desktop matching the reference, installed
# ALONGSIDE his GNOME session.
#
# What it does:
#   * installs Plasma 6 from the Ubuntu archive (resolute ships 6.6.x)
#   * makes Plasma the session he lands in, with GNOME still installed and
#     selectable from the login screen
#   * writes Plasma's own config files so the finished look is there on the
#     first login: purple accent, Breeze Dark, bottom panel with a centred
#     icons-only dock, tray at the right end, launcher at the bottom left
#   * a large clock block on the desktop with the weekday date underneath
#   * the purple/blue wave wallpaper
#
# Usage:
#   bash plasma-look.sh            install and configure (safe to re-run)
#   bash plasma-look.sh --check    only report the packages this would install
#   bash plasma-look.sh --status   show what is installed and configured
#   bash plasma-look.sh --revert   remove all of it and put GNOME back as default
#
# GNOME is never modified: no gsettings, no ~/.config/gtk-*, no GNOME files.

set -uo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/plasma-look"
APT_FILE="$STATE_DIR/apt-added.txt"
BACKUP_DIR="$STATE_DIR/backup"
SHARE_DIR="$HOME/.local/share/plasma-look"
SCHEME_DIR="$HOME/.local/share/color-schemes"
SCHEME_NAME="PurpleLook"
KDEGLOBALS="$HOME/.config/kdeglobals"
APPLETSRC="$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc"
AUTOSTART="$HOME/.config/autostart/plasma-look-first-run.desktop"
SESSION_FILE="/var/lib/AccountsService/users/${USER}"

WALL_URL="https://images.unsplash.com/photo-1618556450991-2f1af64e8191?ixlib=rb-4.1.0&q=85&fm=jpg&crop=entropy&cs=srgb&w=2560"
WALL_PAGE="https://unsplash.com/photos/dQDDMWgvotg"

# verified against the resolute archive: plasma-desktop 6.6.4 (release) / 6.6.7 (updates),
# plasma-workspace 6.6.x, plasma-session-wayland ships /usr/share/wayland-sessions/plasma.desktop,
# kwin 6.6.7, plasma-nm 6.6.7, plasma-pa 6.6.5, powerdevil 6.6.7, breeze 6.6.5, kscreen 6.6.5
PACKAGES="plasma-desktop plasma-workspace plasma-session-wayland kwin-wayland plasma-nm plasma-pa powerdevil breeze plasma-integration kscreen fonts-inter"

ACCENT_RGB="165,109,226"      # purple accent used for focus/hover/selection
BREEZE_ACCENT="61,174,233"    # the Breeze blue this replaces

MODE="apply"

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m    ! %s\033[0m\n' "$*" >&2; }
die()  { printf '\n\033[1;31m!! %s\033[0m\n\n' "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -uo pipefail/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --revert) MODE="revert" ;;
    --status) MODE="status" ;;
    --check)  MODE="check" ;;
    -h|--help) usage ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
  shift
done

SUDO=""
[ "$(id -u)" -eq 0 ] || SUDO="sudo"

have() { command -v "$1" >/dev/null 2>&1; }
pkg_present() { dpkg -s "$1" >/dev/null 2>&1; }
cand() { apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {print $2; exit}'; }

check_packages() {
  local p c missing=""
  for p in $PACKAGES; do
    c=$(cand "$p")
    if [ -z "${c:-}" ] || [ "$c" = "(none)" ]; then
      missing="$missing $p"
    else
      printf '    %-26s %s\n' "$p" "$c"
    fi
  done
  if [ -n "$missing" ]; then
    printf '\n'
    die "not available from this Ubuntu release's archive:$missing
   I will not build Plasma from source or from a PPA, so nothing was installed."
  fi
  return 0
}

apt_install() {
  local pkg="$1"
  if pkg_present "$pkg"; then return 0; fi
  have apt-get || { warn "no apt-get, cannot install $pkg"; return 1; }
  $SUDO apt-get install -y "$pkg" >/dev/null 2>&1 || {
    $SUDO apt-get update -qq >/dev/null 2>&1
    $SUDO apt-get install -y "$pkg" >/dev/null 2>&1
  }
  if pkg_present "$pkg"; then echo "$pkg" >> "$APT_FILE"; return 0; fi
  warn "$pkg: could not be installed"
  return 1
}

install_packages() {
  local p
  for p in $PACKAGES; do apt_install "$p" || true; done
  pkg_present plasma-desktop || die "plasma-desktop did not install; stopping before writing any config"
  have plasmashell || warn "plasmashell is not on PATH; the session may not start"
  have kwin_wayland || have kwin_x11 || warn "no kwin binary found; check the kwin package"
}

# ------------------------------------------------------------------ config ---

write_colorscheme() {
  local src=/usr/share/color-schemes/BreezeDark.colors
  mkdir -p "$SCHEME_DIR"
  if [ -r "$src" ]; then
    sed -e "s/^\(DecorationFocus=\)${BREEZE_ACCENT}/\1${ACCENT_RGB}/" \
        -e "s/^\(DecorationHover=\)${BREEZE_ACCENT}/\1${ACCENT_RGB}/" \
        -e "s/^\(Selection=\)${BREEZE_ACCENT}/\1${ACCENT_RGB}/" \
        "$src" > "$SCHEME_DIR/${SCHEME_NAME}.colors"
    info "colour scheme: ${SCHEME_NAME} derived from the installed BreezeDark"
  else
    warn "$src missing; keeping Breeze Dark as is"
    return 1
  fi
}

write_kdeglobals() {
  mkdir -p "$(dirname "$KDEGLOBALS")"
  [ -f "$KDEGLOBALS" ] && [ ! -f "$BACKUP_DIR/kdeglobals" ] && cp -a "$KDEGLOBALS" "$BACKUP_DIR/kdeglobals"
  cat > "$KDEGLOBALS" <<EOF
[General]
ColorScheme=${SCHEME_NAME}
AccentColor=${ACCENT_RGB}
font=Inter,10,-1,5,50,0,0,0,0,0
menuFont=Inter,10,-1,5,50,0,0,0,0,0
toolBarFont=Inter,9,-1,5,50,0,0,0,0,0
smallestReadableFont=Inter,8,-1,5,50,0,0,0,0,0

[Icons]
Theme=breeze-dark

[KDE]
SingleClick=false
EOF
  info "kdeglobals: colour scheme, purple accent, Inter, Breeze Dark icons"
}

write_appletsrc() {
  [ -f "$APPLETSRC" ] && [ ! -f "$BACKUP_DIR/appletsrc" ] && cp -a "$APPLETSRC" "$BACKUP_DIR/appletsrc"
  cat > "$APPLETSRC" <<EOF
[Containments][1]
activityId=
formfactor=2
immutability=1
lastScreen=0
location=4
plugin=org.kde.panel
wallpaperplugin=org.kde.image

[Containments][1][General]
AppletOrder=2;3;4;5;6;7

[Containments][1][Applets][2]
immutability=1
plugin=org.kde.plasma.kickoff

[Containments][1][Applets][2][Configuration][General]
icon=start-here-kde

[Containments][1][Applets][3]
immutability=1
plugin=org.kde.plasma.panelspacer

[Containments][1][Applets][3][Configuration][General]
expanding=true

[Containments][1][Applets][4]
immutability=1
plugin=org.kde.plasma.icontasks

[Containments][1][Applets][4][Configuration][General]
fill=true
launchers=applications:org.kde.dolphin.desktop,applications:org.kde.konsole.desktop,preferred://browser,applications:org.kde.kate.desktop,applications:systemsettings.desktop
separateLaunchers=true

[Containments][1][Applets][5]
immutability=1
plugin=org.kde.plasma.panelspacer

[Containments][1][Applets][5][Configuration][General]
expanding=true

[Containments][1][Applets][6]
immutability=1
plugin=org.kde.plasma.systemtray

[Containments][1][Applets][7]
immutability=1
plugin=org.kde.plasma.digitalclock

[Containments][2]
formfactor=0
immutability=1
lastScreen=0
location=0
plugin=org.kde.desktopcontainment
wallpaperplugin=org.kde.image

[Containments][2][General]
AppletOrder=10

[Containments][2][Wallpaper][org.kde.image][General]
Image=file://$SHARE_DIR/wallpaper.jpg
FillMode=2

[Containments][2][Applets][10]
immutability=1
plugin=org.kde.plasma.digitalclock

[Containments][2][Applets][10][Configuration][General]
autoFontAndSize=false
fontSize=64
fontWeight=50
showDate=true
dateFormat=custom
customDateFormat=dddd d MMMM yyyy
dateDisplayFormat=1
use24hFormat=1
EOF
  info "appletsrc: bottom panel (launcher, centred icons-only dock, tray, clock) + desktop clock"
}

write_firstrun() {
  mkdir -p "$SHARE_DIR" "$(dirname "$AUTOSTART")"
  cat > "$SHARE_DIR/first-run.sh" <<EOF
#!/bin/sh
# plasma-look.sh — applies the parts that need a running Plasma session, then removes itself.
for i in 1 2 3 4 5 6 7 8 9 10; do
    command -v plasmashell >/dev/null 2>&1 && pgrep -x plasmashell >/dev/null 2>&1 && break
    sleep 2
done
[ -f "$SHARE_DIR/wallpaper.jpg" ] && command -v plasma-apply-wallpaperimage >/dev/null 2>&1 \\
    && plasma-apply-wallpaperimage "$SHARE_DIR/wallpaper.jpg" >/dev/null 2>&1
command -v plasma-apply-colorscheme >/dev/null 2>&1 \\
    && plasma-apply-colorscheme "$SCHEME_NAME" >/dev/null 2>&1
rm -f "$AUTOSTART"
EOF
  chmod +x "$SHARE_DIR/first-run.sh"
  cat > "$AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Name=plasma-look first run
Exec=$SHARE_DIR/first-run.sh
X-KDE-autostart-phase=2
NoDisplay=true
EOF
  info "first-login script: applies the wallpaper and colour scheme, then removes itself"
}

fetch_wallpaper() {
  mkdir -p "$SHARE_DIR"
  if [ -s "$SHARE_DIR/wallpaper.jpg" ] && [ "$(wc -c < "$SHARE_DIR/wallpaper.jpg")" -gt 100000 ]; then
    info "wallpaper: already downloaded"
    return 0
  fi
  have curl || { warn "curl missing, no wallpaper"; return 1; }
  if curl -fsSL --max-time 90 "$WALL_URL" -o "$SHARE_DIR/wallpaper.jpg" 2>/dev/null \
     && [ "$(wc -c < "$SHARE_DIR/wallpaper.jpg")" -gt 100000 ]; then
    info "wallpaper: $(wc -c < "$SHARE_DIR/wallpaper.jpg") bytes from unsplash.com"
    return 0
  fi
  rm -f "$SHARE_DIR/wallpaper.jpg"
  warn "wallpaper download failed; Plasma keeps its own default wallpaper"
  return 1
}

set_default_session() {
  # GDM picks the session from AccountsService for the user
  if [ ! -f "$SESSION_FILE" ]; then
    warn "$SESSION_FILE does not exist; leaving the login session untouched"
    return 1
  fi
  if [ ! -f "$STATE_DIR/previous-xsession" ]; then
    awk -F= '/^XSession=/ {print $2}' "$SESSION_FILE" > "$STATE_DIR/previous-xsession"
    info "remembered session before this change: $(cat "$STATE_DIR/previous-xsession")"
  fi
  if $SUDO sed -i 's/^XSession=.*/XSession=plasma/' "$SESSION_FILE" 2>/dev/null; then
    info "login session set to Plasma (GNOME is still on the login screen as Ubuntu)"
  else
    warn "could not write $SESSION_FILE"
    return 1
  fi
}

# ------------------------------------------------------------------ status ---

do_status() {
  say "Plasma look"
  printf '    %-24s %s\n' "plasma-desktop" "$(pkg_present plasma-desktop && echo installed || echo absent)"
  printf '    %-24s %s\n' "session file" "$([ -f /usr/share/wayland-sessions/plasma.desktop ] && echo present || echo missing)"
  printf '    %-24s %s\n' "remembered session" "$(awk -F= '/^XSession=/ {print $2}' "$SESSION_FILE" 2>/dev/null || echo unknown)"
  printf '    %-24s %s\n' "kdeglobals" "$([ -f "$KDEGLOBALS" ] && echo present || echo missing)"
  printf '    %-24s %s\n' "appletsrc" "$([ -f "$APPLETSRC" ] && echo present || echo missing)"
  printf '    %-24s %s\n' "colour scheme" "$([ -f "$SCHEME_DIR/${SCHEME_NAME}.colors" ] && echo "${SCHEME_NAME}" || echo missing)"
  printf '    %-24s %s\n' "wallpaper" "$([ -s "$SHARE_DIR/wallpaper.jpg" ] && echo "$(wc -c < "$SHARE_DIR/wallpaper.jpg") bytes" || echo missing)"
  printf '    %-24s %s\n' "packages added by me" "$([ -s "$APT_FILE" ] && sort -u "$APT_FILE" | tr '\n' ' ' || echo none)"
}

# ------------------------------------------------------------------ revert ---

do_revert() {
  say "Reverting the Plasma look"
  local p pkgs prev

  # GNOME back as the login session
  if [ -f "$STATE_DIR/previous-xsession" ]; then
    prev=$(cat "$STATE_DIR/previous-xsession")
    [ -n "$prev" ] || prev="ubuntu"
  else
    prev="ubuntu"
  fi
  if [ -f "$SESSION_FILE" ]; then
    $SUDO sed -i "s/^XSession=.*/XSession=${prev}/" "$SESSION_FILE" 2>/dev/null \
      && info "login session back to ${prev}"
  fi

  # our config files
  if [ -f "$BACKUP_DIR/kdeglobals" ]; then cp -a "$BACKUP_DIR/kdeglobals" "$KDEGLOBALS"; info "your previous kdeglobals is back"
  else rm -f "$KDEGLOBALS"; fi
  if [ -f "$BACKUP_DIR/appletsrc" ]; then cp -a "$BACKUP_DIR/appletsrc" "$APPLETSRC"; info "your previous appletsrc is back"
  else rm -f "$APPLETSRC"; fi

  rm -f "$SCHEME_DIR/${SCHEME_NAME}.colors"
  rm -f "$AUTOSTART"
  rm -rf "$SHARE_DIR"
  rm -f "$HOME/.cache/plasma-look-"* 2>/dev/null
  info "removed the colour scheme, first-login script and wallpaper"

  if [ -s "$APT_FILE" ]; then
    pkgs=$(sort -u "$APT_FILE" | tr '\n' ' ')
    info "removing the packages this script installed: $pkgs"
    $SUDO apt-get remove -y --purge $pkgs >/dev/null 2>&1 || warn "some packages could not be removed"
  fi
  rm -f "$APT_FILE"

  rm -rf "$BACKUP_DIR"
  rmdir "$STATE_DIR" 2>/dev/null

  cat <<'EOF'

    GNOME was never touched: same session, same settings, same files.
    Log out and back in to land in the Ubuntu session again.
EOF
}

# -------------------------------------------------------------------- main ---

mkdir -p "$STATE_DIR" "$BACKUP_DIR"
touch "$APT_FILE"

case "$MODE" in
  check)
    say "Packages this script would install"
    check_packages
    ;;
  status)
    do_status
    ;;
  revert)
    do_revert
    ;;
  apply)
    say "Verifying the packages in this release's archive"
    check_packages

    say "Installing Plasma 6"
    install_packages

    say "Wallpaper"
    fetch_wallpaper

    say "Writing Plasma config"
    write_colorscheme
    write_kdeglobals
    write_appletsrc
    write_firstrun

    say "Making Plasma the session he lands in"
    set_default_session

    cat <<'EOF'

    Done. Log out and back in: GDM takes him straight into Plasma.
    GNOME is untouched and still listed on the login screen as "Ubuntu"
    (pick it with the gear icon if Plasma ever misbehaves).

    Undo everything:  bash plasma-look.sh --revert
EOF
    ;;
esac
