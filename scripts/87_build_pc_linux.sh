#!/usr/bin/env bash
# Builds the Linux part of the PC version (since 2026-11-28; a choice of distributions since 2026-12-03): a Linux
# distribution that runs in a chroot inside ColorOS, with a desktop (XFCE), a headless X server (TigerVNC's Xvnc, shown
# by the "Linux" app), input methods (fcitx5 + Mozc), Firefox, a terminal and the user "user" (uid 7000).
#   CX_LINUX=debian (default)  Debian 13 "trixie"  debootstrap from deb.debian.org
#   CX_LINUX=ubuntu            Ubuntu 24.04 LTS    debootstrap from archive.ubuntu.com, Firefox from Mozilla's APT
#                                                  repository (Ubuntu's own Firefox is a snap, which cannot run in a chroot)
#   CX_LINUX=arch              Arch Linux          the official bootstrap tarball, then pacman from the Arch mirrors
# Output: /root/coloros/pc/linux_out/linux-<distro>.erofs (read-only; 81_build_pc_images.sh puts it into odm as
# /odm/linux/rootfs.erofs) and linux-<distro>.txt (id=, name= and install=, the command that installs a package; put
# next to it as distro.txt). At run time
# /odm/bin/cxlinux.sh (scripts/pc/odm/bin) mounts it with a writable layer on top.
# The signing keys and the Arch tarball are pinned in pc/kit/inputs.txt (size and SHA-256). They are taken from $W/dl
# (90_assemble.sh puts them there) or downloaded.
# Usage (in WSL, as root): CX_LINUX=<distro> bash 87_build_pc_linux.sh
#   REBUILD=1 builds the tree again from its base; without it only the settings and the cx-* helpers are applied again
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
S=${CX_SCRIPTS:-/root/cxkit/scripts}
OT=/root/coloros/otatools/bin
IN=$S/pc/kit/inputs.txt
DISTRO=${CX_LINUX:-debian}
W=/root/coloros/pc/linux
R=$W/rootfs-$DISTRO
OUT=/root/coloros/pc/linux_out
# languages that are made ready (cx-base picks the one that matches the Android language; English when none does)
LOCALES="en_US ja_JP zh_CN zh_TW ko_KR de_DE fr_FR es_ES it_IT pt_BR ru_RU"
FFLANGS=(ja zh-cn zh-tw ko de fr es-es it pt-br ru)   # Firefox's language packs (English is built in)
t0=$SECONDS
step() { echo "[$(( SECONDS - t0 ))s] $*"; }
field() { awk -v k="$1" -v n="$2" '$1 == k { print $n; exit }' "$IN"; }
# a pinned input in $W/dl (downloaded when it is not there), checked against inputs.txt; prints its path
need() {
  local k=$1 f size sha url d
  f=$(field "$k" 2); size=$(field "$k" 3); sha=$(field "$k" 4); url=$(field "$k" 5)
  [ -n "$f" ] || { echo "$k is missing in $IN" >&2; return 1; }
  d=$W/dl/$f
  mkdir -p "$W/dl"
  [ -f "$d" ] || { curl -sSfL --retry 3 -o "$d.part" "$url" && mv "$d.part" "$d"; } || { echo "could not download $url" >&2; return 1; }
  if [ "$(stat -c %s "$d")" != "$size" ] || [ "$(sha256sum < "$d" | cut -d' ' -f1)" != "$sha" ]; then
    rm -f "$d"; echo "$f does not match its size and SHA-256 in inputs.txt" >&2; return 1
  fi
  echo "$d"
}

# ---------------------------------------------------------------- what each distribution is made of
# the same programs on all of them (cx-* and the "Linux" app expect them): XFCE, Xvnc, openbox (the window manager of
# the per-app screens), xprop/xclip/wmctrl/rsvg-convert/xmodmap, fcitx5 + Mozc, fonts for CJK and emoji, Firefox.
# librsvg2-common is GTK's SVG loader (a "recommends" on Debian, so not pulled in: without it SVG wallpapers and icons
# stay blank)
APT_PKGS=(
  xfce4 xfce4-terminal xfce4-notifyd xfce4-screenshooter mousepad ristretto thunar-archive-plugin
  adwaita-icon-theme elementary-xfce-icon-theme greybird-gtk-theme dbus-x11 at-spi2-core xdg-utils
  tigervnc-standalone-server x11-xserver-utils xfonts-base openbox x11-utils librsvg2-bin librsvg2-common xclip wmctrl
  locales tzdata fonts-noto-cjk fonts-noto-color-emoji fcitx5 fcitx5-mozc fcitx5-frontend-gtk3 fcitx5-frontend-gtk4
  fcitx5-frontend-qt5 im-config
  sudo ca-certificates curl wget nano less procps psmisc htop file unzip xz-utils bash-completion apt-utils
  sensible-utils python3
)
PAC_PKGS=(
  xfce4 xfce4-notifyd xfce4-screenshooter mousepad ristretto thunar-archive-plugin
  adwaita-icon-theme dbus at-spi2-core xdg-utils
  tigervnc xorg-xmodmap xorg-xrandr xorg-xset xorg-xrdb xorg-xprop xorg-fonts-misc openbox librsvg xclip wmctrl
  tzdata noto-fonts noto-fonts-cjk noto-fonts-emoji fcitx5 fcitx5-mozc fcitx5-gtk fcitx5-qt
  sudo ca-certificates curl wget nano less procps-ng psmisc htop file unzip xz bash-completion python which
)
case $DISTRO in
debian)
  NAME="Debian 13 (trixie)"; FAMILY=apt; SUITE=trixie; MIRROR=http://deb.debian.org/debian
  KEYPKG=debkeyring; KEYRING=usr/share/keyrings/debian-archive-keyring.pgp
  SOURCES="deb $MIRROR trixie main contrib non-free non-free-firmware
deb $MIRROR trixie-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware"
  FIREFOX="firefox-esr ${FFLANGS[*]/#/firefox-esr-l10n-}"
  ;;
ubuntu)
  NAME="Ubuntu 24.04 LTS"; FAMILY=apt; SUITE=noble; MIRROR=http://archive.ubuntu.com/ubuntu
  KEYPKG=ubukeyring; KEYRING=usr/share/keyrings/ubuntu-archive-keyring.gpg
  SOURCES="deb $MIRROR noble main universe
deb $MIRROR noble-updates main universe
deb http://security.ubuntu.com/ubuntu noble-security main universe"
  FIREFOX="firefox ${FFLANGS[*]/#/firefox-l10n-}"
  ;;
arch)
  NAME="Arch Linux"; FAMILY=pacman
  FIREFOX="firefox ${FFLANGS[*]/#/firefox-i18n-}"
  ;;
*) echo "unknown CX_LINUX=$DISTRO (debian, ubuntu or arch)"; exit 1 ;;
esac
mkdir -p "$W" "$OUT"

# ---------------------------------------------------------------- the chroot
# stop what is left running inside (gpg-agent from pacman-key, for example), then unmount
umount_all() {
  local p m
  for p in /proc/[0-9]*; do
    [ "$(readlink "$p/root" 2>/dev/null)" = "$R" ] && kill -9 "${p#/proc/}" 2>/dev/null
  done
  for m in "$R/dev/pts" "$R/dev" "$R/proc" "$R/sys" "$R"; do
    mountpoint -q "$m" && { umount "$m" 2>/dev/null || umount -l "$m"; }
  done
  true
}
trap umount_all EXIT
# WSL's / and /dev are shared mounts: a mount made under a plain bind of /dev would also appear on the real /dev, and
# unmounting it again can take the real /dev/pts away (2026-12-03: then no new WSL session could start, "forkpty
# failed"). So the tree is bind-mounted onto itself as a private mount, and the /dev in it is private too
mount_chroot() {
  mountpoint -q "$R" || mount --bind "$R" "$R"
  mount --make-private "$R"
  mount -t proc proc "$R/proc"; mount -t sysfs sys "$R/sys"
  mount --bind /dev "$R/dev"; mount --make-private "$R/dev"
  mount --bind /dev/pts "$R/dev/pts"
  rm -f "$R/etc/resolv.conf"; cp -L /etc/resolv.conf "$R/etc/resolv.conf"
}

# In this WSL a global sync never finishes (another distribution's virtiofs does not answer). debootstrap calls sync at
# the end, and it resets PATH on the way (PATH=... eval ...), so it runs in its own mount namespace with a sync that does
# nothing bound over /usr/bin/sync (2026-11-30: a sync early in PATH alone was not enough)
NOSYNC=$W/nosync; mkdir -p "$NOSYNC"; printf '#!/bin/sh\nexit 0\n' > "$NOSYNC/sync"; chmod 755 "$NOSYNC/sync"
nosync_run() { unshare --mount --propagation private sh -c 'mount --bind "$0" /usr/bin/sync && exec "$@"' "$NOSYNC/sync" "$@"; }

if [ "${REBUILD:-0}" = 1 ] || [ ! -f "$W/.done-$DISTRO" ]; then
  umount_all
  rm -rf "$R" "$W/.done-$DISTRO" "$W/packages-$DISTRO.log"
  case $FAMILY in
  apt)
    # Debian's/Ubuntu's keys, from their keyring package (pinned): without them debootstrap does not check the signatures
    KD=$W/keyring-$DISTRO
    if [ ! -f "$KD/$KEYRING" ]; then
      deb=$(need "$KEYPKG")
      rm -rf "$KD"; dpkg-deb -x "$deb" "$KD"
    fi
    step "debootstrap ($NAME)"
    nosync_run debootstrap --variant=minbase --arch=amd64 --keyring="$KD/$KEYRING" "$SUITE" "$R" "$MIRROR" \
      > "$W/debootstrap-$DISTRO.log" 2>&1 || { tail -20 "$W/debootstrap-$DISTRO.log"; exit 1; }
    mount_chroot
    printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod 755 "$R/usr/sbin/policy-rc.d"
    printf '%s\n' "$SOURCES" > "$R/etc/apt/sources.list"
    if [ "$DISTRO" = ubuntu ]; then
      # Firefox as a .deb from Mozilla (their key is pinned; their packages win over Ubuntu's snap wrapper). Their
      # repository is https only, so the CA certificates come first
      chroot "$R" /bin/bash -c "export DEBIAN_FRONTEND=noninteractive LC_ALL=C; apt-get update -q && \
        apt-get install -y -q --no-install-recommends ca-certificates" > "$W/packages-$DISTRO.log" 2>&1 \
        || { tail -30 "$W/packages-$DISTRO.log"; exit 1; }
      install -D -m 0644 "$(need mozkey)" "$R/etc/apt/keyrings/packages.mozilla.org.asc"
      echo 'deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main' \
        > "$R/etc/apt/sources.list.d/mozilla.list"
      printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' > "$R/etc/apt/preferences.d/mozilla"
    fi
    step "packages (${#APT_PKGS[@]} and Firefox, with what they need)"
    chroot "$R" /bin/bash -c "export DEBIAN_FRONTEND=noninteractive LC_ALL=C; apt-get update -q && \
      apt-get install -y -q --no-install-recommends ${APT_PKGS[*]} $FIREFOX && apt-get clean" \
      >> "$W/packages-$DISTRO.log" 2>&1 || { tail -30 "$W/packages-$DISTRO.log"; exit 1; }
    rm -rf "$R/var/lib/apt/lists/"* "$R/var/cache/apt/"*.bin "$R/usr/sbin/policy-rc.d"
    ;;
  pacman)
    tarball=$(need archboot)
    step "Arch Linux bootstrap ($(basename "$tarball"))"
    rm -rf "$W/tmp-arch"; mkdir -p "$W/tmp-arch"
    tar --zstd -C "$W/tmp-arch" -xpf "$tarball"
    mv "$W/tmp-arch/root.x86_64" "$R"; rm -rf "$W/tmp-arch"
    mount_chroot
    # pacman cannot work out the free space in a chroot; let it skip that check. Arch's packages carry their manuals,
    # documentation and the translations into every language, and the Noto fonts come in every weight: leave out what is
    # not used here, keeping regular and bold like Debian's fonts-noto-cjk (2026-12-03; /usr/share/licenses stays)
    sed -i 's/^CheckSpace/#CheckSpace/' "$R/etc/pacman.conf"
    keep=; for l in en ja zh ko de fr es it pt ru; do keep="$keep !usr/share/locale/$l*"; done
    weights=; for w in Black DemiLight ExtraLight Light Medium SemiBold Thin ExtraBold Condensed; do
      weights="$weights usr/share/fonts/noto-cjk/*-$w.ttc usr/share/fonts/noto/*-$w*.ttf"
    done
    sed -i -e "/^\[options\]/a NoExtract = usr/share/doc/* usr/share/gtk-doc/* usr/share/man/* usr/share/info/* usr/share/help/*" \
      -e "/^\[options\]/a NoExtract = usr/share/locale/* !usr/share/locale/locale.alias$keep" \
      -e "/^\[options\]/a NoExtract =$weights" "$R/etc/pacman.conf"
    grep -q '^NoExtract = usr/share/locale/' "$R/etc/pacman.conf" || { echo "pacman.conf: NoExtract was not added"; exit 1; }
    printf '%s\n' 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch' \
      'Server = https://fastly.mirror.pkgbuild.com/$repo/os/$arch' > "$R/etc/pacman.d/mirrorlist"
    step "packages (${#PAC_PKGS[@]} and Firefox, with what they need)"
    chroot "$R" /bin/bash -c "export LC_ALL=C; pacman-key --init && pacman-key --populate archlinux && \
      pacman -Syu --noconfirm --needed ${PAC_PKGS[*]} $FIREFOX" \
      > "$W/packages-$DISTRO.log" 2>&1 || { tail -30 "$W/packages-$DISTRO.log"; exit 1; }
    # the downloaded packages (pacman -Scc --noconfirm answers its own question with "no", so they are deleted here)
    rm -rf "$R/var/cache/pacman/pkg/"*
    chroot "$R" gpgconf --homedir /etc/pacman.d/gnupg --kill all > /dev/null 2>&1 || true
    ;;
  esac
  umount_all
  touch "$W/.done-$DISTRO"
fi

# ---------------------------------------------------------------- settings (every run; running them again changes nothing)
step "settings"
mountpoint -q "$R/proc" || mount_chroot
chroot "$R" /usr/bin/env DISTRO="$DISTRO" FAMILY="$FAMILY" LOCALES="$LOCALES" /bin/bash -s <<'EOF'
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
# languages (cx-base sets LANG from the Android language each time Linux starts) and the time zone (likewise)
if [ "$DISTRO" = ubuntu ]; then
  locale-gen $(for l in $LOCALES; do echo "$l.UTF-8"; done) > /dev/null
else
  for l in $LOCALES; do sed -i "s/^# *\($l\.UTF-8 UTF-8\)/\1/" /etc/locale.gen; done
  locale-gen > /dev/null
fi
echo 'LANG=en_US.UTF-8' > /etc/locale.conf
[ "$FAMILY" = apt ] && echo 'LANG=en_US.UTF-8' > /etc/default/locale
[ -L /etc/localtime ] || ln -sf /usr/share/zoneinfo/Etc/UTC /etc/localtime
# Android's network permission: its kernel lets only processes in the groups inet (3003) and net_raw (3004) use the
# network. The user and the package manager's download user join them; the download user drops its other groups before
# it downloads, so inet becomes its main group
getent group aid_inet > /dev/null || groupadd -g 3003 aid_inet
getent group aid_net_raw > /dev/null || groupadd -g 3004 aid_net_raw
getent group aid_media_rw > /dev/null || groupadd -g 1023 aid_media_rw   # Android's storage (/data/media)
case $FAMILY in
apt)    DL_USER=_apt; ADMIN=sudo ;;
pacman) DL_USER=alpm; ADMIN=wheel ;;
esac
if id "$DL_USER" > /dev/null 2>&1; then
  usermod -aG aid_inet,aid_net_raw "$DL_USER"
  usermod -g aid_inet "$DL_USER"
fi
for g in audio video "$ADMIN"; do getent group "$g" > /dev/null || groupadd -r "$g"; done
# the user "user" (uid 7000: from the range Android keeps for ODM (7000-7499). With an app uid (10000 and up), Android's
# firewall for apps in the background (netd's BPF, since Android 15) blocks its network). sudo without a password
id user > /dev/null 2>&1 || useradd -m -u 7000 -U -s /bin/bash user
usermod -aG "$ADMIN,aid_inet,aid_net_raw,aid_media_rw,audio,video" user
passwd -d user > /dev/null
echo 'user ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/user; chmod 0440 /etc/sudoers.d/user
# name resolution (Android's DNS is not visible in the form of resolv.conf, so public DNS servers are used)
rm -f /etc/resolv.conf
printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf
echo linux > /etc/hostname
printf '127.0.0.1 localhost\n127.0.1.1 linux\n::1 localhost ip6-localhost ip6-loopback\n' > /etc/hosts
# XFCE: the screen saver, the screen lock and the power manager are Android's job
mkdir -p /etc/xdg/autostart
for f in xscreensaver light-locker xfce4-power-manager xfce4-screensaver; do
  [ -f /etc/xdg/autostart/$f.desktop ] && ! grep -q '^Hidden=true' /etc/xdg/autostart/$f.desktop \
    && echo "Hidden=true" >> /etc/xdg/autostart/$f.desktop
done
# input method: fcitx5 (cx-base also exports XMODIFIERS and the *_IM_MODULE variables)
[ "$FAMILY" = apt ] && { im-config -n fcitx5 > /dev/null 2>&1 || true; }
# GTK theme, icons and font (the per-app screens have no XFCE settings daemon, so GTK reads them from here)
if [ "$FAMILY" = apt ]; then theme=Greybird icons=elementary-Xfce; else theme=Adwaita icons=Adwaita; fi
install -d -o 7000 -g 7000 /home/user/.config /home/user/.config/gtk-3.0 /home/user/.config/fcitx5
if [ ! -f /home/user/.config/gtk-3.0/settings.ini ]; then
  printf '[Settings]\ngtk-theme-name=%s\ngtk-icon-theme-name=%s\ngtk-font-name=Sans 10\n' "$theme" "$icons" \
    > /home/user/.config/gtk-3.0/settings.ini
  chown 7000:7000 /home/user/.config/gtk-3.0/settings.ini
fi
# wallpaper: xfdesktop's default picture is /usr/share/backgrounds/xfce/xfce-x.svg, which Debian and Ubuntu do not ship
# (the desktop was plain black or blue). Point it at a picture that is there
bg=/usr/share/backgrounds/xfce
if [ ! -e $bg/xfce-x.svg ]; then
  for f in xfce-teal.svg xfce-verticals.svg xfce-blue.jpg; do [ -e $bg/$f ] && { ln -s $f $bg/xfce-x.svg; break; }; done
fi
# fcitx5: the keyboard layout stays US (VNC sends characters (keysyms), so the layout does not matter); Mozc (Japanese)
# is the second input method, switched on with Zenkaku/Hankaku or Ctrl + Space
if [ ! -f /home/user/.config/fcitx5/profile ]; then
  cat > /home/user/.config/fcitx5/profile <<'PROFILE'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=mozc

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=mozc
Layout=

[GroupOrder]
0=Default
PROFILE
  chown 7000:7000 /home/user/.config/fcitx5/profile
fi
# where the app list is shared with Android (/data/cxlinux/apps is mounted here) and where Android's storage appears
mkdir -p /var/lib/cxlinux/apps /mnt/android
rm -rf /tmp/* /var/tmp/*
EOF
step "the Linux-side helpers (cx-*)"
for f in cx-base cx-session cx-desktop cx-app-session cx-apps; do
  install -m 0755 <(tr -d '\r' < "$S/pc/linux/$f") "$R/usr/local/bin/$f"
done
install -D -m 0644 <(tr -d '\r' < "$S/pc/linux/openbox-app.xml") "$R/etc/cxlinux/openbox-app.xml"
# the app list is made again after packages are installed or removed
case $FAMILY in
apt)    install -D -m 0644 <(tr -d '\r' < "$S/pc/linux/99cxlinux-apps") "$R/etc/apt/apt.conf.d/99cxlinux-apps" ;;
pacman) install -D -m 0644 <(tr -d '\r' < "$S/pc/linux/99-cxlinux-apps.hook") "$R/etc/pacman.d/hooks/99-cxlinux-apps.hook" ;;
esac
umount_all
rm -f "$R/etc/resolv.conf"; printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > "$R/etc/resolv.conf"
step "erofs ($(du -sh "$R" | cut -f1))"
rm -f "$OUT/linux-$DISTRO.erofs"
"$OT/mkfs.erofs" -zlz4hc,9 -T 1230768000 "$OUT/linux-$DISTRO.erofs" "$R" > "$W/mkfs-$DISTRO.log" 2>&1 \
  || { tail -20 "$W/mkfs-$DISTRO.log"; exit 1; }
if [ "$FAMILY" = apt ]; then inst="sudo apt install"; else inst="sudo pacman -S"; fi
printf 'id=%s\nname=%s\ninstall=%s\n' "$DISTRO" "$NAME" "$inst" > "$OUT/linux-$DISTRO.txt"
step "OK: $OUT/linux-$DISTRO.erofs ($(( $(stat -c %s "$OUT/linux-$DISTRO.erofs") / 1048576 )) MiB)"
