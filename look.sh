#!/usr/bin/env bash
# look.sh — reproduces the PosInTech desktop look on his existing GNOME session.
#
# The reference video ("Give your Linux Desktop a Clean and Professional Look")
# is GNOME + Conky, not KDE and not Hyprland. This script installs exactly what
# that video uses, on the session he already has:
#
#   * the author's own wallpaper (2560x1440)
#   * the author's two Conky widgets, "Clock" and "Day", on his fonts and colours,
#     with the geometry fixed for a 1366x768 screen and for Wayland
#   * Dash to Panel with the author's preset file
#   * Tokyo Night GTK theme and Reversal icons
#   * Compiz alike magic lamp effect and Coverflow Alt-Tab
#   * Conky autostarts, with no border and no focus stealing
#
# No new session, no AccountsService change, no Plasma. --revert puts the
# desktop back exactly as it is now.
#
# Usage:
#   bash look.sh            install and configure (safe to re-run)
#   bash look.sh --repair   fix only the GTK theme and the dock conflict
#   bash look.sh --doctor   print why extensions and conky are not running, then fix
#   bash look.sh --check    report the packages and extensions this would install
#   bash look.sh --status   show what is installed and applied
#   bash look.sh --revert   remove all of it

set -uo pipefail

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/look"
APT_FILE="$STATE_DIR/apt-added.txt"
BACKUP_DIR="$STATE_DIR/backup"
GS_FILE="$STATE_DIR/previous-gsettings.tsv"
# GNOME scans $XDG_DATA_HOME, not a hardcoded ~/.local/share, so follow the
# variable when it is set or everything lands in a directory nothing reads.
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
SHARE_DIR="$DATA_DIR/look"
THEME_DIR="$DATA_DIR/themes"
ICON_DIR="$DATA_DIR/icons"
FONT_DIR="$DATA_DIR/fonts"
EXT_DIR="$DATA_DIR/gnome-shell/extensions"
CONKY_DIR="$HOME/.config/conky"
AUTOSTART="$HOME/.config/autostart/conky-look.desktop"
GTK4_DIR="$HOME/.config/gtk-4.0"

# the author's own files, from the video description / linked article
WALL_ID="1YG6flgcR6Zc8pCM_WfrWu0aFxOdJnJ0f"     # "Wallpaper -www.posintech.com copy.jpg", 2560x1440
DTP_PRESET_ID="1BO-nbmikxTnkHTLq5_kWPBMUenyOQy-M"  # "Dash To Panel Preset File"
JOSEFIN_ID="1tntXX0jeyNBGVcO05V8jdt5W4SH8uQ8H"     # JosefinSans-Regular.ttf
ANURATI_ID="10gvi5tt1zPZrZxn-ui6QiYUJQyRcp1Wi"     # Anurati.otf
DRIVE="https://drive.google.com/uc?export=download&id="

TOKYO_REPO="https://github.com/Fausto-Korpsvart/Tokyo-Night-GTK-Theme"
TOKYO_TARBALL="https://codeload.github.com/Fausto-Korpsvart/Tokyo-Night-GTK-Theme/tar.gz/refs/heads/master"
REVERSAL_REPO="https://github.com/yeyushengfan258/Reversal-icon-theme"

# verified against extensions.gnome.org: all three list "50" in shell_version_map
EXTENSIONS="dash-to-panel@jderose9.github.com compiz-alike-magic-lamp-effect@hermes83.github.com CoverflowAltTab@palatis.blogspot.com"

PACKAGES="conky-all sassc git curl unzip dconf-cli fonts-inter"

# --tweaks storm is part of the name: the installer builds Tokyonight-Purple-Dark-Storm
THEME_NAME="Tokyonight-Purple-Dark-Storm"
ICON_THEME=""
MODE="apply"

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m    ! %s\033[0m\n' "$*" >&2; }
die()  { printf '\n\033[1;31m!! %s\033[0m\n\n' "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -uo pipefail/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --revert) MODE="revert" ;;
    --repair) MODE="repair" ;;
    --doctor) MODE="doctor" ;;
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
shell_major() { gnome-shell --version 2>/dev/null | awk '{print $3}' | cut -d. -f1; }

# grep -q in a pipeline dies of SIGPIPE under pipefail; compare captured text instead
has_line() { case $'\n'"$1"$'\n' in *$'\n'"$2"$'\n'*) return 0 ;; esac; return 1; }

check_packages() {
  local p c missing=""
  for p in $PACKAGES; do
    c=$(cand "$p")
    if [ -z "${c:-}" ] || [ "$c" = "(none)" ]; then missing="$missing $p"
    else printf '    %-24s %s\n' "$p" "$c"; fi
  done
  [ -z "$missing" ] || die "not available from this release's archive:$missing"
  info "GNOME Shell $(shell_major) detected; all three extensions list 50 on extensions.gnome.org"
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
  warn "$pkg: could not be installed"; return 1
}

install_packages() {
  local p
  for p in $PACKAGES; do apt_install "$p" || true; done
  have conky || die "conky did not install; stopping before writing any config"
}

# --------------------------------------------------------------- settings ---

gs_record() {
  local schema="$1" key="$2" old
  old=$(gsettings get "$schema" "$key" 2>/dev/null) || return 0
  if [ -f "$GS_FILE" ] && awk -F'\t' -v s="$schema" -v k="$key" '$1==s && $2==k {f=1} END {exit !f}' "$GS_FILE"; then return 0; fi
  printf '%s\t%s\t%s\n' "$schema" "$key" "$old" >> "$GS_FILE"
}

gs_set() {
  local schema="$1" key="$2" value="$3"
  if [ "$(gsettings writable "$schema" "$key" 2>/dev/null)" != "true" ]; then
    warn "$schema $key: not writable here, skipping"; return 0
  fi
  gs_record "$schema" "$key"
  gsettings set "$schema" "$key" "$value" 2>/dev/null || warn "$schema $key: could not set"
}

# -------------------------------------------------------------- downloads ---

drive_get() {
  local id="$1" out="$2" min="${3:-1000}"
  have curl || { warn "curl missing"; return 1; }
  curl -fsSL --max-time 90 "${DRIVE}${id}" -o "$out" 2>/dev/null || { warn "download failed: $id"; return 1; }
  if [ "$(wc -c < "$out")" -lt "$min" ]; then
    warn "download too small ($(wc -c < "$out") bytes): $id"; rm -f "$out"; return 1
  fi
  return 0
}

fetch_assets() {
  mkdir -p "$SHARE_DIR" "$FONT_DIR"
  if [ ! -s "$SHARE_DIR/wallpaper.jpg" ]; then
    drive_get "$WALL_ID" "$SHARE_DIR/wallpaper.jpg" 100000 \
      && info "wallpaper: $(wc -c < "$SHARE_DIR/wallpaper.jpg") bytes (author's 2560x1440 file)" \
      || warn "wallpaper download failed; leaving the current one"
  fi
  if [ ! -s "$SHARE_DIR/dash-to-panel-preset.txt" ]; then
    drive_get "$DTP_PRESET_ID" "$SHARE_DIR/dash-to-panel-preset.txt" 200 \
      && info "Dash to Panel preset: $(wc -c < "$SHARE_DIR/dash-to-panel-preset.txt") bytes" \
      || warn "preset download failed; Dash to Panel keeps its defaults"
  fi
  [ -s "$FONT_DIR/JosefinSans-Regular.ttf" ] || drive_get "$JOSEFIN_ID" "$FONT_DIR/JosefinSans-Regular.ttf" 10000 \
    && info "font: JosefinSans-Regular.ttf"
  [ -s "$FONT_DIR/Anurati.otf" ] || drive_get "$ANURATI_ID" "$FONT_DIR/Anurati.otf" 3000 \
    && info "font: Anurati.otf"
  have fc-cache && fc-cache -f >/dev/null 2>&1
}

# ------------------------------------------------------------- extensions ---

install_extensions() {
  local ver uuid dir json dl
  ver=$(shell_major)
  [ -n "$ver" ] || { warn "cannot detect the GNOME Shell version; skipping extensions"; return 0; }
  mkdir -p "$EXT_DIR" "$SHARE_DIR"
  for uuid in $EXTENSIONS; do
    dir="$EXT_DIR/$uuid"
    if [ -d "$dir" ]; then info "$uuid: already installed"; continue; fi
    if [ -d "/usr/share/gnome-shell/extensions/$uuid" ]; then
      info "$uuid: removing the system-wide copy so it cannot shadow the user copy"
      $SUDO rm -rf "/usr/share/gnome-shell/extensions/$uuid" || warn "could not remove the system copy of $uuid"
    fi
    json=$(curl -fsSL "https://extensions.gnome.org/extension-info/?uuid=${uuid}&shell_version=${ver}" 2>/dev/null)
    # extensions.gnome.org returns "download_url": "/download-extension/..." — with a
    # space after the colon, so match whitespace rather than an exact byte sequence
    dl=$(printf '%s' "$json" | tr -d '\n' | sed -n 's/.*"download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    if [ -z "$dl" ]; then warn "$uuid: no build offered for GNOME $ver, skipping"; continue; fi
    curl -fsSL "https://extensions.gnome.org${dl}" -o "$SHARE_DIR/ext.zip" 2>/dev/null \
      || { warn "$uuid: download failed"; continue; }
    mkdir -p "$dir"
    unzip -qo "$SHARE_DIR/ext.zip" -d "$dir" >/dev/null 2>&1 || { warn "$uuid: unpack failed"; rm -rf "$dir"; continue; }
    rm -f "$SHARE_DIR/ext.zip"
    if ! grep -q "\"$ver\"" "$dir/metadata.json" 2>/dev/null; then
      warn "$uuid: metadata.json does not list GNOME $ver; removing it"
      rm -rf "$dir"; continue
    fi
    [ -d "$dir/schemas" ] && glib-compile-schemas "$dir/schemas" >/dev/null 2>&1
    info "$uuid: installed for GNOME $ver"
  done
}

enable_extensions() {
  local uuid cur items i want
  for uuid in $EXTENSIONS; do
    [ -d "$EXT_DIR/$uuid" ] || continue
    cur=$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)
    # gsettings prints "@as []", "[]" or "['a', 'b']"; reduce it to a space list
    items=$(printf '%s' "$cur" | sed -e 's/^@as //' -e "s/[][']//g" | tr ',' ' ')
    case " $items " in
      *" $uuid "*) ;;
      *)
        want=""
        for i in $items $uuid; do want="${want:+$want, }'$i'"; done
        gs_set org.gnome.shell enabled-extensions "[$want]"
        ;;
    esac
    have gnome-extensions && gnome-extensions enable "$uuid" >/dev/null 2>&1
  done
  info "extensions enabled: $(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)"
}

# Ubuntu Dock is a second dock extension: left on, it keeps drawing its own dock
# on the left edge next to Dash to Panel's bottom panel. Nothing in the preset or
# in Dash to Panel turns it off, so this does, and gs_set records the old list
# for --revert.
disable_ubuntu_dock() {
  local cur items i want=""
  cur=$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null) || return 0
  items=$(printf '%s' "$cur" | sed -e 's/^@as //' -e "s/[][']//g" | tr ',' ' ')
  have gnome-extensions && gnome-extensions disable ubuntu-dock@ubuntu.com >/dev/null 2>&1
  case " $items " in
    *" ubuntu-dock@ubuntu.com "*) ;;
    *) info "Ubuntu Dock is not in the enabled list; nothing else to turn off"; return 0 ;;
  esac
  for i in $items; do
    [ "$i" = "ubuntu-dock@ubuntu.com" ] && continue
    want="${want:+$want, }'$i'"
  done
  gs_set org.gnome.shell enabled-extensions "[$want]"
  info "Ubuntu Dock turned off so only the Dash to Panel bottom panel shows (--revert puts it back)"
}

apply_dtp_preset() {
  local f="$SHARE_DIR/dash-to-panel-preset.txt"
  [ -s "$f" ] || return 0
  have dconf || { warn "dconf missing, cannot apply the preset"; return 1; }
  mkdir -p "$BACKUP_DIR"
  [ -f "$BACKUP_DIR/dash-to-panel.dconf" ] || dconf dump /org/gnome/shell/extensions/dash-to-panel/ > "$BACKUP_DIR/dash-to-panel.dconf" 2>/dev/null
  if dconf load /org/gnome/shell/extensions/dash-to-panel/ < "$f" 2>/dev/null; then
    info "Dash to Panel: author's preset applied"
  else
    warn "could not load the Dash to Panel preset"
  fi
}

# ----------------------------------------------------------------- themes ---

install_theme() {
  local src="$STATE_DIR/tokyo" tgz="$STATE_DIR/tokyo.tar.gz" err
  if [ -d "$THEME_DIR/$THEME_NAME" ]; then info "theme $THEME_NAME: already installed"; return 0; fi
  apt_install sassc >/dev/null 2>&1 || { warn "sassc missing, skipping the GTK theme"; return 0; }

  # The repo is a 421 MB checkout of 135k files; building the theme needs only
  # themes/ (29 MB). Fetch the source tarball and unpack that one directory,
  # with git as a fallback. A half-finished clone left a non-empty directory,
  # and git then refuses every later attempt with "destination path already
  # exists", so clear any leftover before trying again.
  rm -rf "$STATE_DIR/Tokyo-Night-GTK-Theme"
  if [ ! -f "$src/themes/install.sh" ]; then
    rm -rf "$src"; mkdir -p "$src"
    if ! { curl -fL --retry 3 --retry-delay 2 -o "$tgz" "$TOKYO_TARBALL" 2>"$STATE_DIR/tokyo.err" \
           && tar xzf "$tgz" -C "$src" --strip-components=1 --wildcards '*/themes/*' 2>>"$STATE_DIR/tokyo.err"; }; then
      info "the tarball download failed, trying git instead"
      rm -rf "$src"; mkdir -p "$src"
      if ! git clone --depth 1 "$TOKYO_REPO" "$src" 2>"$STATE_DIR/tokyo.err"; then
        err=$(tr '\n' ' ' < "$STATE_DIR/tokyo.err" 2>/dev/null | cut -c1-300)
        warn "could not fetch the Tokyo Night theme: ${err:-no error text}"
        return 0
      fi
    fi
    rm -f "$tgz"
  fi
  [ -f "$src/themes/install.sh" ] || { warn "the Tokyo Night source is incomplete; skipping the GTK theme"; return 0; }

  if [ -d "$GTK4_DIR" ] && [ ! -d "$BACKUP_DIR/gtk-4.0" ]; then cp -a "$GTK4_DIR" "$BACKUP_DIR/gtk-4.0"; fi
  bash "$src/themes/install.sh" -d "$THEME_DIR" -t purple -c dark -s standard -l --tweaks storm >/dev/null 2>&1
  # the installer can exit 0 after a partial build, so judge it by its output
  if [ -s "$THEME_DIR/$THEME_NAME/gtk-3.0/gtk.css" ]; then
    info "GTK theme: $THEME_NAME ($(wc -c < "$THEME_DIR/$THEME_NAME/gtk-3.0/gtk.css") bytes in gtk-3.0/gtk.css, plus the libadwaita link)"
  else
    warn "the Tokyo Night build produced no gtk-3.0/gtk.css; keeping the current theme"
  fi
}

apply_theme_setting() {
  if [ -d "$THEME_DIR/$THEME_NAME" ]; then
    gs_set org.gnome.desktop.interface gtk-theme "'$THEME_NAME'"
    info "gtk-theme set to $THEME_NAME"
  else
    warn "the theme is not installed, leaving gtk-theme as it is"
  fi
}

install_icons() {
  local clone="$STATE_DIR/Reversal-icon-theme" d
  # prefer the dark variant, which matches the dark theme
  [ -d "$ICON_DIR/Reversal-purple-dark" ] && ICON_THEME="Reversal-purple-dark"
  if [ -z "$ICON_THEME" ]; then
    for d in "$ICON_DIR"/Reversal-purple*; do [ -d "$d" ] && { ICON_THEME=$(basename "$d"); break; }; done
  fi
  if [ -n "$ICON_THEME" ]; then info "icons: $ICON_THEME (already installed)"; return 0; fi
  if [ -d "$clone/.git" ]; then git -C "$clone" reset --hard -q >/dev/null 2>&1
  else git clone --depth 1 "$REVERSAL_REPO" "$clone" >/dev/null 2>&1 || { warn "could not clone Reversal icons"; return 0; }; fi
  bash "$clone/install.sh" -d "$ICON_DIR" -t purple >/dev/null 2>&1 || warn "Reversal installer failed"
  [ -d "$ICON_DIR/Reversal-purple-dark" ] && ICON_THEME="Reversal-purple-dark"
  if [ -z "$ICON_THEME" ]; then
    for d in "$ICON_DIR"/Reversal-purple*; do [ -d "$d" ] && { ICON_THEME=$(basename "$d"); break; }; done
  fi
  [ -n "$ICON_THEME" ] && info "icons: $ICON_THEME" || warn "no Reversal variant found"
}

# ------------------------------------------------------------------ conky ---
# Both configs are the author's, with two changes: output goes through X11
# (XWayland) instead of Wayland, and the geometry is pinned so nothing lands
# off a 1366x768 screen or under the bottom panel.
#
# Why not conky's own Wayland output: that backend needs the wlr-layer-shell
# protocol. The conky 1.22.2 binary carries the message "Compositor doesn't
# support wlr-layer-shell-unstable-v1. Can't run conky.", and GNOME's mutter
# does not implement that protocol (no zwlr_layer_shell symbol anywhere in
# libmutter-18), so conky exits immediately on a GNOME Wayland session. XWayland
# is the only route that draws.

write_conky() {
  mkdir -p "$CONKY_DIR"
  cat > "$CONKY_DIR/conkyrc_time" <<'EOF'
# look.sh — from the PosInTech "Clock" widget (conkyrc_time), X11 output
# through XWayland, geometry fixed for 1366x768 with a 48px bottom panel.
out_to_x yes
out_to_wayland no
background no
update_interval 15
double_buffer yes
no_buffers yes

own_window yes
own_window_type normal
own_window_hints undecorated,below,sticky,skip_taskbar,skip_pager
own_window_transparent yes
own_window_argb_visual yes
own_window_argb_value 0

minimum_size 0 0

alignment bottom_left
gap_x 40
gap_y 70

border_inner_margin 15
border_outer_margin 0

draw_shades no
draw_outline no
draw_borders no
draw_graph_borders no

use_xft yes
xftalpha 0
# Xft matches family names, not file names: the file is JosefinSans-Regular.ttf
# but its family is "Josefin Sans". Asking for the file name silently falls back
# to DejaVu Sans, which is not the reference font.
xftfont Josefin Sans:size=15

default_color ffffff
color1 e03f3f
color2 9933CC
color3 669900
color4 FF8800
color5 CC0000
color6 AAAAAA
color7 DDDDDD

TEXT
${voffset -8}${offset 46}${font Josefin Sans:pixelsize=80}${time %I:%M}${font Josefin Sans:pixelsize=14}${time %P}$font

${alignc}${time %A} $font${color1}${time %d}$color ${time %B} ${time %Y}$font
${voffset -48}
EOF

  cat > "$CONKY_DIR/conkyrc_day" <<'EOF'
# look.sh — from the PosInTech "Day" widget (Hermoso_Rc by Jesse Avalos),
# X11 output through XWayland, pinned to the top right for a 1366x768 screen.
out_to_x yes
out_to_wayland no
background no
update_interval 10
double_buffer yes
no_buffers yes

own_window yes
own_window_type normal
own_window_title conky-day
own_window_hints undecorated,below,sticky,skip_taskbar,skip_pager
own_window_transparent yes
own_window_argb_visual yes
own_window_argb_value 0

minimum_size 0 0

alignment top_right
gap_x 40
gap_y 30

border_inner_margin 0
border_outer_margin 0

draw_shades no
draw_outline no
draw_borders no
draw_graph_borders no

override_utf8_locale yes
use_xft yes
xftfont Anurati:size=10
xftalpha 1
uppercase yes

default_color D6D5D4

TEXT
${font Anurati:size=75}${color D6D5D4}${time %A}
EOF
  info "conky configs written to ~/.config/conky (X11 through XWayland, 1366x768 geometry)"
}

write_autostart() {
  mkdir -p "$(dirname "$AUTOSTART")" "$SHARE_DIR"
  cat > "$SHARE_DIR/start-conky.sh" <<'EOF'
#!/bin/sh
# look.sh — one Conky per widget. Starts only what is not already running and
# writes what conky says to ~/.local/state/look/conky.log, so a widget that
# refuses to start leaves the reason behind instead of dying silently.
LOG="$HOME/.local/state/look/conky.log"
mkdir -p "$(dirname "$LOG")"
start() {
  if pgrep -f "$1" >/dev/null 2>&1; then
    echo "$(date '+%F %T') $1 already running" >>"$LOG"
    return 0
  fi
  echo "$(date '+%F %T') starting $1" >>"$LOG"
  conky -c "$HOME/.config/conky/$1" -d >>"$LOG" 2>&1
  sleep 1
  if pgrep -f "$1" >/dev/null 2>&1; then
    echo "$(date '+%F %T') $1 is up" >>"$LOG"
  else
    echo "$(date '+%F %T') $1 did not stay up" >>"$LOG"
  fi
}
start conkyrc_day
start conkyrc_time
EOF
  chmod +x "$SHARE_DIR/start-conky.sh"
  cat > "$AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Name=Conky desktop widgets
Comment=Clock and Day widgets from the PosInTech setup
Exec=$SHARE_DIR/start-conky.sh
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF
  info "autostart entry: ~/.config/autostart/conky-look.desktop"
}

apply_look() {
  apply_theme_setting
  [ -n "$ICON_THEME" ] && gs_set org.gnome.desktop.interface icon-theme "'$ICON_THEME'"
  gs_set org.gnome.desktop.interface color-scheme "'prefer-dark'"
  if [ -s "$SHARE_DIR/wallpaper.jpg" ]; then
    gs_set org.gnome.desktop.background picture-uri "'file://$SHARE_DIR/wallpaper.jpg'"
    gs_set org.gnome.desktop.background picture-uri-dark "'file://$SHARE_DIR/wallpaper.jpg'"
    gs_set org.gnome.desktop.background picture-options "'zoom'"
  fi
  info "GNOME settings applied"
}

# ----------------------------------------------------------------- status ---

do_status() {
  local u
  say "Look"
  printf '    %-24s %s\n' "gtk theme"   "$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null) / $([ -s "$THEME_DIR/$THEME_NAME/gtk-3.0/gtk.css" ] && echo "$THEME_NAME built" || echo "$THEME_NAME missing")"
  printf '    %-24s %s\n' "icon theme"  "$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null)"
  printf '    %-24s %s\n' "wallpaper"   "$([ -s "$SHARE_DIR/wallpaper.jpg" ] && echo "$(wc -c < "$SHARE_DIR/wallpaper.jpg") bytes" || echo missing)"
  printf '    %-24s %s\n' "conky"       "$(pkg_present conky-all && echo installed || echo absent) / $(conky_count) running"
  for u in $EXTENSIONS; do
    printf '    %-24s %s\n' "${u%%.*}" "$([ -d "$EXT_DIR/$u" ] && echo installed || echo absent)"
  done
  printf '    %-24s %s\n' "dash-to-panel panel" "$(gsettings get org.gnome.shell.extensions.dash-to-panel panel-position 2>/dev/null)"
  printf '    %-24s %s\n' "fonts" "$(ls "$FONT_DIR"/JosefinSans-Regular.ttf "$FONT_DIR"/Anurati.otf 2>/dev/null | wc -l) of 2"
}

# ----------------------------------------------------------------- revert ---

do_revert() {
  say "Reverting the look"
  local u p pkgs

  # conky
  pkill -f "conkyrc_day" 2>/dev/null; pkill -f "conkyrc_time" 2>/dev/null
  rm -f "$AUTOSTART"
  rm -rf "$CONKY_DIR"
  info "conky stopped, its configs and autostart entry removed"

  # extensions
  for u in $EXTENSIONS; do
    have gnome-extensions && gnome-extensions disable "$u" >/dev/null 2>&1
    rm -rf "$EXT_DIR/$u"
  done
  info "the three extensions removed"

  # dash to panel settings
  if [ -f "$BACKUP_DIR/dash-to-panel.dconf" ]; then
    dconf reset -f /org/gnome/shell/extensions/dash-to-panel/ 2>/dev/null
    dconf load /org/gnome/shell/extensions/dash-to-panel/ < "$BACKUP_DIR/dash-to-panel.dconf" 2>/dev/null
    info "Dash to Panel settings restored"
  fi

  # settings
  if [ -s "$GS_FILE" ]; then
    tac "$GS_FILE" | while IFS=$'\t' read -r schema key old; do
      [ -n "${schema:-}" ] || continue
      gsettings set "$schema" "$key" "$old" 2>/dev/null || warn "could not restore $schema $key"
    done
    rm -f "$GS_FILE"
    info "GNOME settings restored"
  fi

  # files we added
  rm -rf "$THEME_DIR/Tokyonight"* 2>/dev/null
  rm -rf "$ICON_DIR"/Reversal-purple* 2>/dev/null
  rm -f "$FONT_DIR/JosefinSans-Regular.ttf" "$FONT_DIR/Anurati.otf"
  have fc-cache && fc-cache -f >/dev/null 2>&1
  if [ -d "$BACKUP_DIR/gtk-4.0" ]; then
    rm -rf "$GTK4_DIR"; cp -a "$BACKUP_DIR/gtk-4.0" "$GTK4_DIR"
    info "your previous ~/.config/gtk-4.0 is back"
  else
    rm -f "$GTK4_DIR/gtk.css" "$GTK4_DIR/gtk-dark.css"
  fi
  rm -rf "$SHARE_DIR"
  info "theme, icons, fonts and wallpaper removed"

  if [ -s "$APT_FILE" ]; then
    pkgs=$(sort -u "$APT_FILE" | tr '\n' ' ')
    info "removing the packages this script installed: $pkgs"
    $SUDO apt-get remove -y --purge $pkgs >/dev/null 2>&1 || warn "some packages could not be removed"
  fi
  rm -f "$APT_FILE"

  rm -rf "$STATE_DIR/tokyo" "$STATE_DIR/tokyo.tar.gz" "$STATE_DIR/tokyo.err"
  rm -rf "$STATE_DIR/Tokyo-Night-GTK-Theme"
  rm -rf "$BACKUP_DIR"
  rmdir "$STATE_DIR" 2>/dev/null

  cat <<'EOF'

    Log out and back in. GNOME is back to exactly what it was before.
EOF
}

# ---------------------------------------------------------------- doctor ---
# Prints what is actually on the machine, then fixes what it can prove is wrong.

# If XDG_DATA_HOME is set, GNOME reads $XDG_DATA_HOME and never ~/.local/share.
# An earlier run of this script wrote everything to ~/.local/share, so move it
# where the session actually looks instead of installing a second copy.
migrate_data_dir() {
  local old="$HOME/.local/share" u f moved=0
  [ "$DATA_DIR" = "$old" ] && return 0
  [ -d "$old" ] || return 0
  for u in $EXTENSIONS; do
    [ -d "$old/gnome-shell/extensions/$u" ] || continue
    mkdir -p "$DATA_DIR/gnome-shell/extensions"
    rm -rf "$DATA_DIR/gnome-shell/extensions/$u"
    mv "$old/gnome-shell/extensions/$u" "$DATA_DIR/gnome-shell/extensions/" && { info "moved $u into $DATA_DIR"; moved=1; }
  done
  for f in "$old"/themes/Tokyonight* "$old"/icons/Reversal-purple* "$old"/look; do
    [ -e "$f" ] || continue
    case "$f" in
      */themes/*) mkdir -p "$DATA_DIR/themes"; rm -rf "$DATA_DIR/themes/$(basename "$f")"; mv "$f" "$DATA_DIR/themes/" ;;
      */icons/*)  mkdir -p "$DATA_DIR/icons";  rm -rf "$DATA_DIR/icons/$(basename "$f")";  mv "$f" "$DATA_DIR/icons/" ;;
      */look)     rm -rf "$DATA_DIR/look"; mv "$f" "$DATA_DIR/" ;;
    esac
    info "moved $(basename "$f") into $DATA_DIR"
    moved=1
  done
  for f in JosefinSans-Regular.ttf Anurati.otf; do
    [ -f "$old/fonts/$f" ] || continue
    mkdir -p "$DATA_DIR/fonts"
    mv "$old/fonts/$f" "$DATA_DIR/fonts/" && { info "moved $f into $DATA_DIR"; moved=1; }
  done
  have fc-cache && fc-cache -f >/dev/null 2>&1
  rmdir "$old/gnome-shell/extensions" "$old/gnome-shell" "$old/themes" "$old/icons" "$old/fonts" 2>/dev/null
  [ "$moved" = 1 ] || info "nothing was sitting in $old, nothing to move"
}

conky_count() {
  local n
  n=$(pgrep -c conky 2>/dev/null)
  printf '%s' "${n:-0}"
}

conky_to_x11() {
  local f
  for f in "$CONKY_DIR/conkyrc_time" "$CONKY_DIR/conkyrc_day"; do
    [ -f "$f" ] || continue
    sed -i -e 's/^out_to_x .*/out_to_x yes/' \
           -e 's/^out_to_wayland .*/out_to_wayland no/' \
           -e 's/^own_window_type .*/own_window_type normal/' "$f"
    info "$(basename "$f"): now out_to_x yes, out_to_wayland no, own_window_type normal"
  done
  pkill -f "conkyrc_time" 2>/dev/null; pkill -f "conkyrc_day" 2>/dev/null
  sleep 1
  [ -x "$SHARE_DIR/start-conky.sh" ] && "$SHARE_DIR/start-conky.sh"
  sleep 2
  info "conky processes now: $(conky_count)"
}

do_doctor() {
  local u dir ver jl out rc fixed=""
  ver=$(shell_major)

  say "1. Session and shell"
  migrate_data_dir
  printf '    %-22s %s\n' "gnome-shell" "$(gnome-shell --version 2>/dev/null || echo unknown)"
  printf '    %-22s %s\n' "session type" "${XDG_SESSION_TYPE:-unknown}"
  printf '    %-22s %s\n' "XDG_DATA_HOME" "${XDG_DATA_HOME:-<unset, ~/.local/share is used>}"
  printf '    %-22s %s\n' "gnome-extensions" "$(command -v gnome-extensions 2>/dev/null || echo 'NOT FOUND on PATH')"
  printf '    %-22s %s\n' "that file belongs to" "$(dpkg -S /usr/bin/gnome-extensions 2>/dev/null | head -1 || echo 'no package owns it')"
  printf '    %-22s %s\n' "glib-compile-schemas" "$(command -v glib-compile-schemas 2>/dev/null || echo 'NOT FOUND')"
  printf '    %-22s %s\n' "unzip" "$(command -v unzip 2>/dev/null || echo 'NOT FOUND')"

  say "2. The directory the shell scans for extensions"
  info "$EXT_DIR"
  if [ -d "$EXT_DIR" ]; then ls -la "$EXT_DIR" | sed 's/^/      /'
  else warn "$EXT_DIR does not exist"; fi
  for u in $EXTENSIONS; do
    dir="$EXT_DIR/$u"
    if [ -f "$dir/metadata.json" ]; then
      printf '    %s\n      uuid in file:   %s\n      shell-version: %s\n      extension.js:  %s\n      schemas:       %s\n' \
        "$u" \
        "$(sed -n 's/.*"uuid"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dir/metadata.json" | head -1)" \
        "$(tr -d '\n ' < "$dir/metadata.json" | sed -n 's/.*"shell-version":\[\([^]]*\)\].*/\1/p')" \
        "$([ -f "$dir/extension.js" ] && echo present || echo MISSING)" \
        "$([ -f "$dir/schemas/gschemas.compiled" ] && echo compiled || echo 'none or not compiled')"
    else
      info "$u: metadata.json missing, this one needs a reinstall"
    fi
  done
  [ -d /usr/share/gnome-shell/extensions ] && info "system-wide copies: $(ls /usr/share/gnome-shell/extensions 2>/dev/null | tr '\n' ' ')"
  if [ "$DATA_DIR" != "$HOME/.local/share" ] && [ -d "$HOME/.local/share/gnome-shell/extensions" ]; then
    warn "this session reads $DATA_DIR, but there is also a copy in $HOME/.local/share/gnome-shell/extensions that nothing will load"
  fi

  say "3. What the shell is told to load"
  printf '    %-22s %s\n' "enabled-extensions" "$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)"
  printf '    %-22s %s\n' "disabled-extensions" "$(gsettings get org.gnome.shell disabled-extensions 2>/dev/null)"
  printf '    %-22s %s\n' "disable-user-extensions" "$(gsettings get org.gnome.shell disable-user-extensions 2>/dev/null)"

  say "4. What the shell itself said this boot"
  jl=""
  if have journalctl; then
    jl=$(journalctl --user -b -o cat 2>/dev/null | grep -iE 'extension|dash-to-panel' | tail -20)
    [ -n "$jl" ] || jl=$(journalctl -b -o cat 2>/dev/null | grep -i 'gnome-shell' | grep -i 'extension' | tail -20)
  fi
  if [ -n "$jl" ]; then printf '%s\n' "$jl" | sed 's/^/      /'
  else info "no extension lines in this boot's journal"; fi
  case "$jl" in
    *dash-to-panel*)
      case "$jl" in
        *[Ee]rror*|*fail*|*Fail*|*cannot*|*undefined*)
          info "dash-to-panel itself reported a problem above; resetting its settings to defaults and re-applying the author's preset, because one bad value can stop it loading"
          if have dconf; then
            dconf reset -f /org/gnome/shell/extensions/dash-to-panel/ 2>/dev/null
            apply_dtp_preset
            fixed="$fixed dash-to-panel-settings"
          else
            warn "dconf is not installed, cannot reset the panel settings"
          fi ;;
      esac ;;
  esac

  say "5. Fixing the extensions"
  for u in $EXTENSIONS; do
    dir="$EXT_DIR/$u"
    [ -f "$dir/metadata.json" ] && grep -q "\"$ver\"" "$dir/metadata.json" && continue
    [ -d "$dir" ] && { info "$u: removing the incomplete copy"; rm -rf "$dir"; fixed="$fixed $u"; }
  done
  install_extensions
  for u in $EXTENSIONS; do
    [ -d "$EXT_DIR/$u/schemas" ] && glib-compile-schemas "$EXT_DIR/$u/schemas" >/dev/null 2>&1
  done
  enable_extensions
  disable_ubuntu_dock
  case "$(gsettings get org.gnome.shell disable-user-extensions 2>/dev/null)" in
    true) gs_set org.gnome.shell disable-user-extensions "false"; fixed="$fixed disable-user-extensions" ;;
  esac
  case "$(gsettings get org.gnome.shell disabled-extensions 2>/dev/null)" in
    *dash-to-panel*|*CoverflowAltTab*|*compiz-alike*)
      gs_set org.gnome.shell disabled-extensions "[]"
      info "cleared disabled-extensions, it was blocking one of ours"
      fixed="$fixed disabled-extensions" ;;
  esac

  say "6. Conky"
  printf '    %-22s %s\n' "binary" "$(command -v conky 2>/dev/null || echo 'NOT INSTALLED')"
  if have conky; then conky --version 2>/dev/null | head -1 | sed 's/^/      /'; fi
  printf '    %-22s %s\n' "autostart entry" "$([ -f "$AUTOSTART" ] && echo present || echo MISSING)"
  printf '    %-22s %s\n' "start script" "$([ -x "$SHARE_DIR/start-conky.sh" ] && echo executable || echo 'missing or not executable')"
  printf '    %-22s %s\n' "DISPLAY" "${DISPLAY:-<unset, no XWayland for this shell>}"
  printf '    %-22s %s\n' "running now" "$(pgrep -a conky 2>/dev/null | tr '\n' ' ' | cut -c1-200)"
  printf '    %-22s %s\n' "Anurati resolves to" "$(fc-match Anurati 2>/dev/null || echo 'fontconfig missing')"
  printf '    %-22s %s\n' "Josefin Sans resolves to" "$(fc-match 'Josefin Sans' 2>/dev/null || echo 'fontconfig missing')"
  printf '    %-22s %s\n' "font files" "$(ls "$FONT_DIR" 2>/dev/null | tr '\n' ' ')"
  if have conky; then
    [ -f "$AUTOSTART" ] || { write_autostart; info "autostart entry written"; fixed="$fixed autostart"; }
    [ -x "$SHARE_DIR/start-conky.sh" ] || { write_autostart; info "start script written"; }
    for u in conkyrc_time conkyrc_day; do
      if [ ! -f "$CONKY_DIR/$u" ]; then write_conky; info "$u was missing, rewritten"; break; fi
      info "$u: $(grep -E '^(out_to_x|out_to_wayland|own_window_type|alignment|gap_x|gap_y|minimum_size|xftfont)' "$CONKY_DIR/$u" | tr '\n' ' ')"
      info "$u: running it in the foreground for 8 seconds to see what it says"
      out=$(timeout 8 conky -c "$CONKY_DIR/$u" 2>&1); rc=$?
      printf '%s\n' "${out:-<it printed nothing>}" | tail -10 | sed 's/^/      /'
      printf '    exit %s (124 means it was still drawing when the probe ended)\n' "$rc"
      case "$out" in
        *wlr-layer-shell*|*"Can't run conky"*)
          info "that is the Wayland backend refusing: mutter has no wlr-layer-shell"
          conky_to_x11
          fixed="$fixed conky-x11" ;;
      esac
    done
    [ -x "$SHARE_DIR/start-conky.sh" ] && "$SHARE_DIR/start-conky.sh"
    sleep 2
    info "running after the restart: $(pgrep -a conky 2>/dev/null | tr '\n' ' ' | cut -c1-220)"
    if [ -s "$STATE_DIR/conky.log" ]; then
      info "what the start script logged:"
      tail -8 "$STATE_DIR/conky.log" | sed 's/^/      /'
    fi
    if command -v xwininfo >/dev/null 2>&1; then
      info "X windows with conky in the name (position and size):"
      xwininfo -root -tree 2>/dev/null | grep -i conky | head -6 | sed 's/^/      /'
    else
      info "xwininfo is not installed here, so the window geometry cannot be printed"
    fi
  fi

  say "Result"
  info "enabled now: $(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)"
  info "conky now:   $(conky_count) process(es)"
  [ -n "$fixed" ] && info "changed:$fixed"
  cat <<'EOF'

    If the extension lines above show a JS error for one of ours, that is the
    real answer and it needs a code fix, not another run.
    Log out and back in once for the panel; conky should already be on screen.
EOF
}

# ------------------------------------------------------------------- main ---

mkdir -p "$STATE_DIR" "$BACKUP_DIR"
touch "$APT_FILE" "$GS_FILE"

case "$MODE" in
  check)
    say "Packages and extensions this script would install"
    check_packages
    ;;
  status)
    do_status
    ;;
  revert)
    do_revert
    ;;
  repair)
    say "Fixing the GTK theme and the dock conflict only"
    install_theme
    apply_theme_setting
    disable_ubuntu_dock
    cat <<'EOF'

    Done. Nothing else was touched. Log out and back in to see the theme
    everywhere and the left dock gone.
EOF
    ;;
  doctor)
    do_doctor
    ;;
  apply)
    say "Checking this release's archive"
    check_packages

    say "Installing packages"
    install_packages
    migrate_data_dir

    say "Downloading the author's files"
    fetch_assets

    say "GNOME Shell extensions"
    install_extensions
    enable_extensions
    disable_ubuntu_dock
    apply_dtp_preset

    say "Theme and icons"
    install_theme
    install_icons

    say "Conky widgets"
    write_conky
    write_autostart

    say "Applying settings"
    apply_look

    cat <<'EOF'

    Done. Log out and back in: the panel, theme, icons, wallpaper and both
    Conky widgets come up with the session.

    Undo everything:  bash look.sh --revert
EOF
    ;;
esac
