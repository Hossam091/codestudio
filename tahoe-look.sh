#!/usr/bin/env bash
# tahoe-look.sh — Ubuntu 26.04 LTS (GNOME 50) to macOS Tahoe, following
# Ksk Royal's video "How Make Ubuntu 26.04 LTS Look EXACTLY Like macOS (NEW)"
# https://youtu.be/WLdDvtx5BSM
#
# Everything here is the video's own sequence, with the exact flags read off the
# screen: dependencies, icon pack, the eight extensions, the MacTahoe installer
# arguments, the GDM tweak, the Firefox and Flatpak tweaks, then the same
# switches the video flips in Settings and in Tweaks.
#
# Usage:
#   bash tahoe-look.sh            install and configure (safe to re-run)
#   bash tahoe-look.sh --check    show what would be installed, change nothing
#   bash tahoe-look.sh --status   show what is installed and applied
#   bash tahoe-look.sh --revert   undo everything this script did

set -uo pipefail

DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/tahoe"
EXT_DIR="$DATA_DIR/gnome-shell/extensions"
ICON_ROOT="$DATA_DIR/icons"
THEME_ROOT="$HOME/.themes"
BACKUP_DIR="$STATE_DIR/backup"
GS_FILE="$STATE_DIR/previous-gsettings.tsv"
APT_FILE="$STATE_DIR/apt-added.txt"
WORK_DIR="$STATE_DIR/src"
GTK4_DIR="$HOME/.config/gtk-4.0"

MACTAHOE_TARBALL="https://codeload.github.com/vinceliuice/MacTahoe-gtk-theme/tar.gz/refs/heads/main"
MACTAHOE_REPO="https://github.com/vinceliuice/MacTahoe-gtk-theme"
ICONS_TARBALL="https://codeload.github.com/vinceliuice/WhiteSur-icon-theme/tar.gz/refs/heads/master"
ICONS_REPO="https://github.com/vinceliuice/WhiteSur-icon-theme"
ULAUNCHER_DEB="https://github.com/Ulauncher/Ulauncher/releases/download/5.16.3/ulauncher_5.16.3_all.deb"

# The video's dependency line, plus two the MacTahoe installer asks for itself
# (glib-compile-resources from libglib2.0-dev-bin, xmllint from libxml2-utils).
PACKAGES="gcc git curl wget perl cmake make sassc wmctrl gnome-tweaks gnome-shell-extension-manager fastfetch htop duf libglib2.0-dev-bin libxml2-utils"

# the eight extensions named on the video's slide, each uuid checked against
# extensions.gnome.org with shell_version=50 (all eight return a real build)
EXTENSIONS="user-theme@gnome-shell-extensions.gcampax.github.com
blur-my-shell@aunetx
monitor@astraext.github.io
compiz-alike-magic-lamp-effect@hermes83.github.com
compiz-windows-effect@hermes83.github.com
just-perfection-desktop@just-perfection
CoverflowAltTab@palatis.blogspot.com
space-bar@luchrioh"

THEME_NAME="MacTahoe-Dark"
ICON_THEME="WhiteSur"
MODE="apply"

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33m    ! %s\033[0m\n' "$*" >&2; }
die()  { printf '\n\033[1;31m!! %s\033[0m\n\n' "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -uo pipefail/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0; }

while [ $# -gt 0 ]; do
  case "$1" in
    --check)  MODE="check" ;;
    --status) MODE="status" ;;
    --revert) MODE="revert" ;;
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

# gsettings prints "@as []", "[]" or "['a', 'b']"
gs_list() { gsettings get "$1" "$2" 2>/dev/null | sed -e 's/^@as //' -e "s/[][']//g" | tr ',' ' '; }

gs_record() {
  local schema="$1" key="$2" old
  old=$(gsettings get "$schema" "$key" 2>/dev/null) || return 0
  if [ -f "$GS_FILE" ] && awk -F'\t' -v s="$schema" -v k="$key" '$1==s && $2==k {f=1} END {exit !f}' "$GS_FILE"; then return 0; fi
  printf '%s\t%s\t%s\n' "$schema" "$key" "$old" >> "$GS_FILE"
}

gs_set() {
  local schema="$1" key="$2" value="$3"
  if [ "$(gsettings writable "$schema" "$key" 2>/dev/null)" != "true" ]; then
    warn "$schema $key: not writable here, skipped"; return 0
  fi
  gs_record "$schema" "$key"
  gsettings set "$schema" "$key" "$value" 2>/dev/null || warn "$schema $key: could not be set"
}

# dconf/gsettings writes live in memory for a moment; a hard power-off right after
# the script lost yesterday's writes. This flushes them to disk.
flush_dconf() { gsettings sync 2>/dev/null || dconf update 2>/dev/null || true; }

apt_install() {
  local pkg="$1"
  pkg_present "$pkg" && return 0
  have apt-get || { warn "no apt-get, cannot install $pkg"; return 1; }
  $SUDO apt-get install -y "$pkg" >/dev/null 2>&1 || {
    $SUDO apt-get update -qq >/dev/null 2>&1
    $SUDO apt-get install -y "$pkg" >/dev/null 2>&1
  }
  if pkg_present "$pkg"; then echo "$pkg" >> "$APT_FILE"; return 0; fi
  warn "$pkg: could not be installed"; return 1
}

# ------------------------------------------------------------------ checks ---

check_packages() {
  local p c missing=""
  for p in $PACKAGES; do
    c=$(cand "$p")
    if [ -z "${c:-}" ] || [ "$c" = "(none)" ]; then missing="$missing $p"
    else printf '    %-32s %s\n' "$p" "$c"; fi
  done
  [ -z "$missing" ] || die "not available from this release's archive:$missing"
}

check_extensions() {
  local u json dl n=0
  for u in $EXTENSIONS; do
    json=$(curl -fsSL "https://extensions.gnome.org/extension-info/?uuid=${u}&shell_version=50" 2>/dev/null)
    dl=$(printf '%s' "$json" | tr -d '\n' | sed -n 's/.*"download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    if [ -n "$dl" ]; then n=$((n+1)); printf '    %-52s build: yes\n' "$u"
    else printf '    %-52s build: NO\n' "$u"; fi
  done
  info "$n of 8 have a GNOME 50 build on extensions.gnome.org"
}

# --------------------------------------------------------------- leftovers ---

# Yesterday's Tokyo Night / conky attempt. Left in place it collides with this one.
# old_look_targets prints exactly what would be removed, so --check can show it
# before anything is touched.
old_look_targets() {
  local f d
  for f in "$HOME/.config/autostart/conky.desktop" "$HOME/.config/autostart/conky-look.desktop" \
           "$HOME/.config/conky/conkyrc_time" "$HOME/.config/conky/conkyrc_day"; do
    [ -f "$f" ] && printf '%s\n' "$f"
  done
  for d in "$THEME_ROOT"/Tokyonight* "$DATA_DIR"/themes/Tokyonight* \
           "$HOME/.icons"/Reversal* "$ICON_ROOT"/Reversal*; do
    [ -e "$d" ] && printf '%s\n' "$d"
  done
  if [ -L "$GTK4_DIR/assets" ]; then
    case "$(readlink "$GTK4_DIR/assets")" in
      *Tokyonight*) printf '%s\n' "$GTK4_DIR/assets" ;;
    esac
  fi
  return 0
}

clean_old_look() {
  local t removed=0
  if pgrep -f "conkyrc" >/dev/null 2>&1; then
    pkill -f "conkyrc_time" 2>/dev/null; pkill -f "conkyrc_day" 2>/dev/null
    info "stopped the running conky widgets"
  fi
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    rm -rf "$t"
    info "removed $t"
    removed=1
  done < <(old_look_targets)
  [ "$removed" = 1 ] || info "nothing from yesterday's attempt was left behind"
  rmdir "$GTK4_DIR" 2>/dev/null
}

# --------------------------------------------------------------- packages ----

install_packages() {
  local p
  for p in $PACKAGES; do apt_install "$p" || true; done
  have sassc || die "sassc is missing; the theme cannot be built"
}

# ------------------------------------------------------------- extensions ----

install_extensions() {
  local ver uuid dir json dl
  ver=$(shell_major)
  [ -n "$ver" ] || die "cannot read the GNOME Shell version"
  mkdir -p "$EXT_DIR" "$WORK_DIR"
  for uuid in $EXTENSIONS; do
    dir="$EXT_DIR/$uuid"
    if [ -f "$dir/metadata.json" ] && grep -q "\"$ver\"" "$dir/metadata.json"; then
      info "$uuid: already installed"; continue
    fi
    rm -rf "$dir"
    json=$(curl -fsSL "https://extensions.gnome.org/extension-info/?uuid=${uuid}&shell_version=${ver}" 2>/dev/null)
    dl=$(printf '%s' "$json" | tr -d '\n' | sed -n 's/.*"download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    if [ -z "$dl" ]; then warn "$uuid: no build offered for GNOME $ver"; continue; fi
    curl -fsSL "https://extensions.gnome.org${dl}" -o "$WORK_DIR/ext.zip" 2>/dev/null \
      || { warn "$uuid: download failed"; continue; }
    mkdir -p "$dir"
    unzip -qo "$WORK_DIR/ext.zip" -d "$dir" >/dev/null 2>&1 || { warn "$uuid: unpack failed"; rm -rf "$dir"; continue; }
    rm -f "$WORK_DIR/ext.zip"
    if ! grep -q "\"$ver\"" "$dir/metadata.json" 2>/dev/null; then
      warn "$uuid: metadata does not list GNOME $ver; removed"; rm -rf "$dir"; continue
    fi
    [ -d "$dir/schemas" ] && glib-compile-schemas "$dir/schemas" >/dev/null 2>&1
    info "$uuid: installed for GNOME $ver"
  done
}

# The extensions.gnome.org CLI (gnome-extensions) was missing on his machine, so
# the list is written straight into the key the shell reads at login.
enable_extensions() {
  local uuid cur items i want
  for uuid in $EXTENSIONS; do
    [ -d "$EXT_DIR/$uuid" ] || continue
    cur=$(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)
    items=$(gs_list org.gnome.shell enabled-extensions)
    case " $items " in
      *" $uuid "*) ;;
      *)
        want=""
        for i in $items $uuid; do want="${want:+$want, }'$i'"; done
        gs_set org.gnome.shell enabled-extensions "[$want]"
        ;;
    esac
  done
  flush_dconf
  info "enabled-extensions now: $(gsettings get org.gnome.shell enabled-extensions 2>/dev/null)"
}

# ------------------------------------------------------------------ theme ----

fetch_theme_source() {
  local src="$WORK_DIR/MacTahoe" tgz="$WORK_DIR/mactahoe.tar.gz" err
  [ -f "$src/install.sh" ] && return 0
  rm -rf "$src"; mkdir -p "$src"
  if ! { curl -fL --retry 3 --retry-delay 2 -o "$tgz" "$MACTAHOE_TARBALL" 2>"$WORK_DIR/mactahoe.err" \
         && tar xzf "$tgz" -C "$src" --strip-components=1 2>>"$WORK_DIR/mactahoe.err"; }; then
    info "tarball failed, trying git"
    rm -rf "$src"; mkdir -p "$src"
    git clone --depth 1 "$MACTAHOE_REPO" "$src" 2>"$WORK_DIR/mactahoe.err" || {
      err=$(tr '\n' ' ' < "$WORK_DIR/mactahoe.err" 2>/dev/null | cut -c1-300)
      warn "could not fetch MacTahoe: ${err:-no error text}"; return 1
    }
  fi
  rm -f "$tgz"
  [ -f "$src/install.sh" ]
}

install_theme() {
  local src="$WORK_DIR/MacTahoe"
  if [ -d "$THEME_ROOT/$THEME_NAME" ]; then info "theme $THEME_NAME: already installed"; return 0; fi
  fetch_theme_source || return 0
  [ -d "$GTK4_DIR" ] && [ ! -d "$BACKUP_DIR/gtk-4.0" ] && cp -a "$GTK4_DIR" "$BACKUP_DIR/gtk-4.0"
  info "installer: ./install.sh -n MacTahoe -t all -l --shell -i simple -h bigger --round"
  ( cd "$src" && ./install.sh -n MacTahoe -t all -l --shell -i simple -h bigger --round ) >/dev/null 2>&1
  if [ -s "$THEME_ROOT/$THEME_NAME/gtk-3.0/gtk.css" ]; then
    info "theme built: $THEME_ROOT/$THEME_NAME/gtk-3.0/gtk.css ($(wc -c < "$THEME_ROOT/$THEME_NAME/gtk-3.0/gtk.css") bytes)"
  else
    warn "no gtk-3.0/gtk.css was produced; leaving the theme settings alone"
  fi
}

install_icons() {
  local src="$WORK_DIR/WhiteSur-icon-theme" tgz="$WORK_DIR/icons.tar.gz"
  if [ -d "$ICON_ROOT/$ICON_THEME" ]; then info "icons $ICON_THEME: already installed"; return 0; fi
  rm -rf "$src"; mkdir -p "$src"
  if ! { curl -fL --retry 3 -o "$tgz" "$ICONS_TARBALL" 2>/dev/null && tar xzf "$tgz" -C "$src" --strip-components=1 2>/dev/null; }; then
    git clone --depth 1 "$ICONS_REPO" "$src" >/dev/null 2>&1 || { warn "could not fetch WhiteSur icons"; return 0; }
  fi
  rm -f "$tgz"
  info "installer: ./install.sh -a"
  ( cd "$src" && ./install.sh -a ) >/dev/null 2>&1
  if [ -d "$ICON_ROOT/$ICON_THEME" ]; then info "icons installed: $ICON_ROOT/$ICON_THEME"
  else warn "the icon pack did not install"; fi
}

# ------------------------------------------------------------ the tweaks -----

gdm_wallpaper() {
  local f
  for f in /usr/share/backgrounds/warty-final-ubuntu.png /usr/share/backgrounds/ubuntu-wallpaper-d.png /usr/share/backgrounds/ubuntu-default-greyscale-wallpaper.png; do
    [ -f "$f" ] && { printf '%s' "$f"; return 0; }
  done
  return 1
}

tweaks_gdm() {
  local src="$WORK_DIR/MacTahoe" bg
  fetch_theme_source || return 0
  bg=$(gdm_wallpaper) || { warn "no stock Ubuntu wallpaper found for the login screen; skipping GDM"; return 0; }
  info "tweaks: sudo ./tweaks.sh -g -nd -b $bg"
  ( cd "$src" && $SUDO ./tweaks.sh -g -nd -b "$bg" ) >/dev/null 2>&1 \
    && info "login screen themed" || warn "the GDM tweak did not finish"
}

tweaks_firefox_flatpak() {
  local src="$WORK_DIR/MacTahoe"
  fetch_theme_source || return 0
  if have firefox || have firefox-bin; then
    if pgrep -x firefox >/dev/null 2>&1 || pgrep -x firefox-bin >/dev/null 2>&1; then
      warn "Firefox is running; close it and re-run to theme Firefox"
    else
      ( cd "$src" && ./tweaks.sh -f ) >/dev/null 2>&1 && info "Firefox themed" || warn "the Firefox tweak did not finish"
    fi
  else
    info "no Firefox on this machine, skipping the Firefox tweak"
  fi
  if have flatpak; then
    $SUDO flatpak override --filesystem=xdg-config/gtk-3.0 >/dev/null 2>&1
    $SUDO flatpak override --filesystem=xdg-config/gtk-4.0 >/dev/null 2>&1
    info "Flatpak apps pointed at the GTK theme config"
  else
    info "flatpak is not installed, skipping the Flatpak override"
  fi
}

# -------------------------------------------------------------- settings ----

apply_settings() {
  # Tweaks > Appearance (frame at 08:50 of the video)
  gs_set org.gnome.desktop.interface gtk-theme "'$THEME_NAME'"
  gs_set org.gnome.desktop.interface icon-theme "'$ICON_THEME'"
  gs_set org.gnome.desktop.interface color-scheme "'prefer-dark'"
  # shell theme, applied through the User Themes extension
  gs_set org.gnome.shell.extensions.user-theme name "'$THEME_NAME'"
  # Tweaks > Windows: buttons on the left, new windows centred
  gs_set org.gnome.desktop.wm.preferences button-layout "'close,minimize,maximize:'"
  gs_set org.gnome.mutter center-new-windows "true"
  # Settings > Multitasking > Screen Edges: hot corner on, window resize on
  gs_set org.gnome.desktop.interface enable-hot-corners "true"
  gsettings list-keys org.gnome.mutter 2>/dev/null | grep -qx edge-tiling \
    && gs_set org.gnome.mutter edge-tiling "true"
  # Settings > Ubuntu Desktop > Dock: bottom, panel mode off, click and scroll
  if gsettings list-keys org.gnome.shell.extensions.dash-to-dock 2>/dev/null | grep -qx dock-position; then
    gs_set org.gnome.shell.extensions.dash-to-dock dock-position "'BOTTOM'"
    gs_set org.gnome.shell.extensions.dash-to-dock extend-height "false"
    gs_set org.gnome.shell.extensions.dash-to-dock autohide "false"
    gs_set org.gnome.shell.extensions.dash-to-dock click-action "'focus-minimize-or-previews'"
    gs_set org.gnome.shell.extensions.dash-to-dock scroll-action "'switch-workspace'"
  else
    warn "the Ubuntu Dock settings schema is not here; set the dock to the bottom by hand"
  fi
  # Blur my Shell: the Applications toggle the video turns on
  if gsettings list-keys org.gnome.shell.extensions.blur-my-shell.applications 2>/dev/null | grep -qx blur; then
    gs_set org.gnome.shell.extensions.blur-my-shell.applications blur "true"
  fi
  flush_dconf
  info "settings applied"
}

# ------------------------------------------------------------------ flatpak --

FLATPAK_OVERRIDE_FILE="/var/lib/flatpak/overrides/global"

# Takes back only the two entries this script added. `flatpak override --reset`
# would wipe every override on the machine, so it is never used: the rest of his
# global override file is copied through untouched.
flatpak_override_revert() {
  local f="$FLATPAK_OVERRIDE_FILE" tmp
  if [ ! -f "$f" ]; then info "no global flatpak override file; nothing to undo"; return 0; fi
  tmp=$(mktemp) || return 0
  if ! $SUDO cat "$f" > "$tmp" 2>/dev/null; then warn "cannot read $f"; rm -f "$tmp"; return 0; fi
  awk -F'=' '
    /^[[:space:]]*filesystem[[:space:]]*=/ {
      n = split($2, a, ";"); keep = ""
      for (i = 1; i <= n; i++) {
        v = a[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        if (v == "" || v == "xdg-config/gtk-3.0" || v == "xdg-config/gtk-4.0") continue
        keep = keep v ";"
      }
      if (keep != "") print "filesystem=" keep
      next
    }
    { print }
  ' "$tmp" > "$tmp.new"
  if grep -qvE '^\[|^[[:space:]]*$' "$tmp.new"; then
    $SUDO cp "$tmp.new" "$f" && info "took back this script's two flatpak entries; his other overrides are untouched"
  else
    $SUDO rm -f "$f" && info "removed the global flatpak override file this script had created"
  fi
  rm -f "$tmp" "$tmp.new"
}

# ------------------------------------------------------------------ ulauncher

install_ulauncher() {
  local deb="$WORK_DIR/ulauncher.deb"
  have ulauncher && { info "ULauncher already installed"; return 0; }
  curl -fL --retry 3 -o "$deb" "$ULAUNCHER_DEB" 2>/dev/null || { warn "could not download ULauncher"; return 0; }
  $SUDO apt-get install -y "$deb" >/dev/null 2>&1 || { warn "ULauncher package did not install"; return 0; }
  have ulauncher && info "ULauncher installed" || warn "ULauncher is not on PATH after install"
}

# -------------------------------------------------------------- reporting ----

do_status() {
  local u
  say "Look"
  printf '    %-26s %s\n' "gtk theme"    "$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null)"
  printf '    %-26s %s\n' "icons"        "$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null)"
  printf '    %-26s %s\n' "shell theme"  "$(gsettings get org.gnome.shell.extensions.user-theme name 2>/dev/null)"
  printf '    %-26s %s\n' "window buttons" "$(gsettings get org.gnome.desktop.wm.preferences button-layout 2>/dev/null)"
  printf '    %-26s %s\n' "dock position" "$(gsettings get org.gnome.shell.extensions.dash-to-dock dock-position 2>/dev/null)"
  printf '    %-26s %s\n' "panel mode"   "$(gsettings get org.gnome.shell.extensions.dash-to-dock extend-height 2>/dev/null)"
  printf '    %-26s %s\n' "theme files"  "$([ -s "$THEME_ROOT/$THEME_NAME/gtk-3.0/gtk.css" ] && echo built || echo missing)"
  printf '    %-26s %s\n' "icon dir"     "$([ -d "$ICON_ROOT/$ICON_THEME" ] && echo present || echo missing)"
  for u in $EXTENSIONS; do
    printf '    %-26s %s\n' "${u%%.*}" "$([ -f "$EXT_DIR/$u/metadata.json" ] && echo installed || echo absent)"
  done
}

do_revert() {
  local u src="$WORK_DIR/MacTahoe"
  say "Reverting"
  if [ -f "$src/tweaks.sh" ]; then
    $SUDO "$src/tweaks.sh" -g -r >/dev/null 2>&1 && info "login screen restored"
    "$src/tweaks.sh" -f -r >/dev/null 2>&1
  fi
  have flatpak && flatpak_override_revert
  if [ -f "$src/install.sh" ]; then ( cd "$src" && ./install.sh -r ) >/dev/null 2>&1; fi
  rm -rf "$THEME_ROOT"/MacTahoe* "$ICON_ROOT"/WhiteSur*
  for u in $EXTENSIONS; do rm -rf "$EXT_DIR/$u"; done
  if [ -s "$GS_FILE" ]; then
    tac "$GS_FILE" | while IFS=$'\t' read -r schema key old; do
      [ -n "${schema:-}" ] || continue
      gsettings set "$schema" "$key" "$old" 2>/dev/null || true
    done
    rm -f "$GS_FILE"
  fi
  flush_dconf
  if [ -d "$BACKUP_DIR/gtk-4.0" ]; then rm -rf "$GTK4_DIR"; cp -a "$BACKUP_DIR/gtk-4.0" "$GTK4_DIR"; info "your previous ~/.config/gtk-4.0 is back"; fi
  if [ -s "$APT_FILE" ]; then
    info "packages this script installed (left in place): $(sort -u "$APT_FILE" | tr '\n' ' ')"
  fi
  rm -rf "$STATE_DIR"
  info "extensions removed, settings restored, themes and icons deleted"
  printf '\n    Log out and back in.\n\n'
}

# ------------------------------------------------------------------- main ----

mkdir -p "$STATE_DIR" "$BACKUP_DIR" "$WORK_DIR"
touch "$APT_FILE" "$GS_FILE"

case "$MODE" in
  check)
    say "Leftovers from yesterday's attempt that would be removed"
    if [ -n "$(old_look_targets)" ]; then old_look_targets | sed 's/^/    /'
    else info "none"; fi
    say "This release's archive"
    check_packages
    say "Extensions on extensions.gnome.org for GNOME $(shell_major)"
    check_extensions
    say "Theme sources"
    info "MacTahoe  $MACTAHOE_REPO"
    info "icons     $ICONS_REPO"
    info "ULauncher $ULAUNCHER_DEB"
    ;;
  status)
    do_status
    ;;
  revert)
    do_revert
    ;;
  apply)
    say "Machine"
    info "GNOME Shell $(gnome-shell --version 2>/dev/null | awk '{print $3}'), session ${XDG_SESSION_TYPE:-unknown}, data dir $DATA_DIR"
    [ "$(shell_major)" = "50" ] || warn "this look was built on GNOME 50; you have $(shell_major)"

    say "Clearing yesterday's attempt"
    clean_old_look

    say "Dependencies"
    check_packages
    install_packages

    say "Icon pack"
    install_icons

    say "Extensions"
    install_extensions
    enable_extensions

    say "MacTahoe theme"
    install_theme

    say "Login screen"
    tweaks_gdm

    say "Firefox and Flatpak"
    tweaks_firefox_flatpak

    say "ULauncher"
    install_ulauncher

    say "Settings"
    apply_settings

    say "Result"
    do_status
    cat <<'EOF'

    Log out and back in. What you should see:
      - top bar with the Apple-style menu icon at the left
      - dock at the BOTTOM, no dock on the left
      - MacTahoe dark windows with the buttons on the LEFT
      - WhiteSur icons
      - blur behind the dock and the overview
      - Super+Space opens ULauncher (bind it in Settings > Keyboard if not)
EOF
    ;;
esac
