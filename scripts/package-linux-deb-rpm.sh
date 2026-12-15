#!/usr/bin/env bash
# Build .deb and .rpm packages for both Linux architectures from the
# binaries build-linux produces.
#
# Usage: VERSION=v0.21.0-9-gabcdef0 BUILD=build OUTDIR=dist \
#          scripts/package-linux-deb-rpm.sh
#
# Requires dpkg-deb and rpmbuild (package rpm on Ubuntu/Debian hosts).
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
version=${VERSION:-$(git -C "$repo" describe --tags --always --dirty)}
build=${BUILD:-$repo/build}
outdir=${OUTDIR:-$repo/dist}
# rpmbuild runs %install from its own BUILD directory, so the paths baked
# into the generated spec must be absolute.
[[ $build = /* ]] || build="$repo/$build"
[[ $outdir = /* ]] || outdir="$repo/$outdir"
maintainer=${MAINTAINER:-"Linxiong <klx1204@users.noreply.github.com>"}

# Split git-describe output into package versions. Debian wants a leading
# digit and no dash in the upstream version; RPM keeps the dash between
# Version and Release, so the commit count and hash move into Release.
raw=${version#v}
dirty=
if [[ $raw == *-dirty ]]; then
  dirty=1
  raw=${raw%-dirty}
fi
if [[ $raw =~ ^([0-9]+(\.[0-9]+)*)(-([0-9]+)-g([0-9a-f]+))?$ ]]; then
  base=${BASH_REMATCH[1]}
  count=${BASH_REMATCH[4]:-}
  hash=${BASH_REMATCH[5]:-}
else
  base=0.0.0
  count=1
  hash=$(printf '%s' "$raw" | tr -cd 'A-Za-z0-9.' | tr 'A-Z' 'a-z')
  [[ -n $hash ]] || hash=unknown
fi
if [[ -n $count ]]; then
  deb_up="${base}+git${count}.g${hash}"
  rpm_rel="${count}.g${hash}"
else
  deb_up="${base}"
  rpm_rel=1
fi
if [[ -n $dirty ]]; then
  deb_up="${deb_up}+dirty"
  rpm_rel="${rpm_rel}.dirty"
fi
deb_version="${deb_up}-1"

work=$(mktemp -d "${TMPDIR:-/tmp}/falcon-pkg.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$outdir"

for arch in amd64 arm64; do
  case $arch in
    amd64) deb_arch=amd64; rpm_arch=x86_64 ;;
    arm64) deb_arch=arm64; rpm_arch=aarch64 ;;
  esac
  bin="$build/falcon-linux-$arch"
  if [[ ! -x $bin ]]; then
    echo "missing $bin; run make build-linux first" >&2
    exit 1
  fi

  # ---- .deb ----
  stage="$work/deb-$arch"
  mkdir -p "$stage/DEBIAN" "$stage/usr/bin" \
    "$stage/usr/share/applications" \
    "$stage/usr/share/icons/hicolor/256x256/apps" \
    "$stage/usr/share/doc/falcon"
  install -m755 "$bin" "$stage/usr/bin/falcon"
  install -m644 "$repo/packaging/falcon.desktop" \
    "$stage/usr/share/applications/falcon.desktop"
  install -m644 "$repo/examples/falcon/icon/falcon-256.png" \
    "$stage/usr/share/icons/hicolor/256x256/apps/falcon.png"
  install -m644 "$repo/LICENSE" "$stage/usr/share/doc/falcon/copyright"
  (cd "$stage" && find usr -type f -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)
  installed_size=$(du -sk "$stage" | cut -f1)
  cat > "$stage/DEBIAN/control" <<EOF
Package: falcon
Version: ${deb_version}
Section: x11
Priority: optional
Architecture: ${deb_arch}
Maintainer: ${maintainer}
Installed-Size: ${installed_size}
Depends: libc6 (>= 2.28), libegl1, libgl1, libwayland-client0, libwayland-egl1, libxkbcommon0
Description: Terminal emulator built on go-term and go-gui
 Falcon is a GPU-accelerated terminal emulator built on go-term and the
 go-gui framework. The Linux build is cgo-free; all Go dependencies are
 compiled into the binary. Needs an OpenGL-capable driver and system fonts.
EOF
  deb="$outdir/falcon_${deb_version}_${deb_arch}.deb"
  dpkg-deb --build --root-owner-group "$stage" "$deb" >/dev/null
  echo "built $deb"

  # ---- .rpm ----
  rpm_top="$work/rpm-$arch"
  mkdir -p "$rpm_top"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
  spec="$work/falcon-$arch.spec"
  cat > "$spec" <<EOF
%define debug_package %{nil}
%define __os_install_post %{nil}
AutoReqProv: no

Name: falcon
Version: ${base}
Release: ${rpm_rel}
Summary: Terminal emulator built on go-term and go-gui
License: MIT
URL: https://github.com/go-gui-org/go-term
BuildArch: ${rpm_arch}
Requires: glibc >= 2.28
Recommends: libEGL.so.1()(64bit)
Recommends: libGL.so.1()(64bit)
Recommends: libwayland-client.so.0()(64bit)
Recommends: libwayland-egl.so.1()(64bit)
Recommends: libxkbcommon.so.0()(64bit)

%description
Falcon is a GPU-accelerated terminal emulator built on go-term and the
go-gui framework. The Linux build is cgo-free; all Go dependencies are
compiled into the binary. Needs an OpenGL-capable driver and system fonts.

%install
mkdir -p %{buildroot}/usr/bin
mkdir -p %{buildroot}/usr/share/applications
mkdir -p %{buildroot}/usr/share/icons/hicolor/256x256/apps
mkdir -p %{buildroot}/usr/share/doc/falcon
install -m755 "${bin}" %{buildroot}/usr/bin/falcon
install -m644 "${repo}/packaging/falcon.desktop" %{buildroot}/usr/share/applications/falcon.desktop
install -m644 "${repo}/examples/falcon/icon/falcon-256.png" %{buildroot}/usr/share/icons/hicolor/256x256/apps/falcon.png
install -m644 "${repo}/LICENSE" %{buildroot}/usr/share/doc/falcon/copyright

%files
/usr/bin/falcon
/usr/share/applications/falcon.desktop
/usr/share/icons/hicolor/256x256/apps/falcon.png
/usr/share/doc/falcon/copyright
EOF
  rpmbuild -bb --target "$rpm_arch" --define "_topdir $rpm_top" "$spec" >"$work/rpmbuild-$arch.log"
  rpm="$outdir/falcon-${base}-${rpm_rel}.${rpm_arch}.rpm"
  cp "$rpm_top/RPMS/$rpm_arch/falcon-${base}-${rpm_rel}.${rpm_arch}.rpm" "$rpm"
  echo "built $rpm"
done
