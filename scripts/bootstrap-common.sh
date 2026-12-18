#!/bin/bash

set -euo pipefail

: "${ISO_SOURCE:?ISO_SOURCE is required}"
: "${ISO_TARGET:?ISO_TARGET is required}"

BOOTSTRAP_PREFIX="${BOOTSTRAP_PREFIX:-$ISO_TARGET/tools}"
BOOTSTRAP_WORKDIR="${BOOTSTRAP_WORKDIR:-$ISO_TARGET/.bootstrap-work}"
MOONBASE_ROOT="${MOONBASE_ROOT:-$ISO_TARGET/var/lib/lunar/moonbase/core}"
# Same value lunar uses for $PLATFORM (optimize.lunar)
MODULE_PLATFORM="${MODULE_PLATFORM:-$(printf '%s\n' "${ISO_ARCH:-$(uname -m)}" | sed 's/i[3456]86/x86/')}"
# lunar's last-resort source cache, tried after a module's own mirrors
BOOTSTRAP_LRESORT_URL="${BOOTSTRAP_LRESORT_URL:-http://download.lunar-linux.org/lunar/cache}"

if [ -f "$ISO_SOURCE/conf/modules.bootstrap" ]; then
  # shellcheck disable=SC1091
  . "$ISO_SOURCE/conf/modules.bootstrap"
fi

BOOTSTRAP_TOOLCHAIN_FETCH_MODULES="${BOOTSTRAP_TOOLCHAIN_FETCH_MODULES:-kernel-headers gmp mpfr libmpc}"
BOOTSTRAP_TOOLCHAIN_SUPPORT_MODULES="${BOOTSTRAP_TOOLCHAIN_SUPPORT_MODULES:-gmp mpfr libmpc}"
BOOTSTRAP_CROSS_TEMP_TOOLS="${BOOTSTRAP_CROSS_TEMP_TOOLS:-m4 ncurses bash coreutils file findutils gawk grep gzip make patch sed tar xz}"
BOOTSTRAP_CHROOT_TEMP_TOOLS="${BOOTSTRAP_CHROOT_TEMP_TOOLS:-installwatch diffutils gettext perl bison zlib python ninja meson texinfo util-linux}"
BOOTSTRAP_IGNORE_MODULES="${BOOTSTRAP_IGNORE_MODULES:-cmake dialog less ncurses python-setuptools python-wheel python-build python-installer dbus systemd gnu-efi pciutils kbd iptables iproute2 check autoconf-archive python-markupsafe python-jinja2 python-pyelftools kmod Linux-PAM cracklib shadow e2fsprogs rpmunpack procps}"

bootstrap_default_target()
{
  local host cpu

  host="${BOOTSTRAP_HOST:-${ISO_BUILD:-$(gcc -dumpmachine)}}"
  cpu="${host%%-*}"
  printf '%s\n' "${cpu}-lfs-linux-gnu"
}

bootstrap_log()
{
  echo "[bootstrap] $*"
}

bootstrap_ignore_module()
{
  local module="$1"
  local ignored

  for ignored in $BOOTSTRAP_IGNORE_MODULES; do
    if [ "$ignored" = "$module" ]; then
      return 0
    fi
  done
  return 1
}

bootstrap_expand_dependency_alias()
{
  local dep="$1"

  case "$dep" in
    %SSL|%OSSL)
      printf '%s\n' "openssl"
      ;;
    *)
      printf '%s\n' "$dep"
      ;;
  esac
}

ensure_dir()
{
  mkdir -p "$@"
}

fetch_url()
{
  if command -v wget >/dev/null 2>&1; then
    wget --tries=3 --timeout=60 -O "$2" "$1"
  else
    curl -fL --retry 2 --connect-timeout 60 -o "$2" "$1"
  fi
}

# source_matches FILE VFY
# Whether FILE matches every checksum in VFY: lunar's SOURCEn_VFY values
# (md5:, sha1:, sha256: or sha512: and the hex digest), separated by
# spaces. A type sha*sum/md5sum can't check is no match.
source_matches()
{
  local file="$1" vfy sum

  for vfy in $2; do
    case "${vfy%%:*}" in
      md5|sha1|sha256|sha512) ;;
      *) return 1 ;;
    esac
    sum="$("${vfy%%:*}sum" "$file" | cut -d ' ' -f 1)" || return 1
    [ "$sum" = "${vfy#*:}" ] || return 1
  done
}

# source_cache_add FILE VFY
# Keep a copy of the downloaded FILE in $ISO_SOURCE_CACHE, if it matches
# its checksums: a later build takes it from there.
source_cache_add()
{
  local name="${1##*/}"

  [ -n "${ISO_SOURCE_CACHE:-}" ] && [ "$2" != "-" ] || return 0
  if ! source_matches "$1" "$2"; then
    bootstrap_log "WARNING: $name doesn't match its checksum, not added to the source cache"
    return 0
  fi
  mkdir -p "$ISO_SOURCE_CACHE"
  cp "$1" "$ISO_SOURCE_CACHE/.$name.tmp" &&
    mv "$ISO_SOURCE_CACHE/.$name.tmp" "$ISO_SOURCE_CACHE/$name"
}

# source_cache_prune
# Remove the files of $ISO_SOURCE_CACHE that no build has taken or added
# for $ISO_SOURCE_CACHE_DAYS days (60 by default): taking a file touches it.
source_cache_prune()
{
  local days="${ISO_SOURCE_CACHE_DAYS:-60}"

  [ -n "${ISO_SOURCE_CACHE:-}" ] && [ -d "$ISO_SOURCE_CACHE" ] || return 0
  if ! [[ "$days" =~ ^[0-9]+$ ]]; then
    echo "[bootstrap] ERROR: ISO_SOURCE_CACHE_DAYS must be a number of days, not '$days'" >&2
    return 1
  fi
  find "$ISO_SOURCE_CACHE" -maxdepth 1 -type f -mtime +"$days" -print -delete |
    sed 's|^.*/|[bootstrap] Source cache: removed unused |'
}

# download_file DEST VFY URL...
# Take DEST from $ISO_SOURCE_CACHE when a copy there matches VFY (its
# checksums, "-" for none; see source_matches), else try each URL in order
# and keep the first one that downloads.
download_file()
{
  local dest="$1"
  local vfy="$2"
  local name="${1##*/}"
  local url cached
  shift 2

  if [ -f "$dest" ]; then
    return 0
  fi

  mkdir -p "$(dirname "$dest")"
  if [ -n "${ISO_SOURCE_CACHE:-}" ] && [ "$vfy" != "-" ] && [ -f "$ISO_SOURCE_CACHE/$name" ]; then
    cached="$ISO_SOURCE_CACHE/$name"
    if source_matches "$cached" "$vfy"; then
      cp "$cached" "$dest.tmp" && mv "$dest.tmp" "$dest"
      touch "$cached"
      bootstrap_log "From the source cache: $name"
      return 0
    fi
    # a re-rolled file, or a damaged copy: download it again
    bootstrap_log "Source cache: $name doesn't match its checksum, downloading it"
    rm -f "$cached"
  fi
  for url in "$@"; do
    if fetch_url "$url" "$dest.tmp"; then
      mv "$dest.tmp" "$dest"
      source_cache_add "$dest" "$vfy"
      return 0
    fi
    rm -f "$dest.tmp"
    bootstrap_log "Download failed: $url"
  done

  echo "[bootstrap] ERROR: could not download ${dest##*/} from any of: $*" >&2
  return 1
}

# Like lunar, a zlocal override wins over the core module.
module_dir()
{
  local module="$1"
  local zlocal="${MOONBASE_ROOT%/*}/zlocal/$module"
  local path

  if [ -f "$zlocal/DETAILS" ] || [ -f "$zlocal/DETAILS.$MODULE_PLATFORM" ]; then
    printf '%s\n' "$zlocal"
    return 0
  fi

  path="$(find "$MOONBASE_ROOT" -mindepth 1 -maxdepth 4 -type f \
            \( -path "*/$module/DETAILS" -o -path "*/$module/DETAILS.$MODULE_PLATFORM" \) | head -n 1)"
  [ -n "$path" ] || return 1
  dirname "$path"
}

# Path of a module file; like lunar, FILE.$PLATFORM always replaces FILE.
module_file()
{
  local dir

  dir="$(module_dir "$1")" || return 1
  if [ -f "$dir/$2.$MODULE_PLATFORM" ]; then
    printf '%s\n' "$dir/$2.$MODULE_PLATFORM"
  else
    printf '%s\n' "$dir/$2"
  fi
}

module_exists()
{
  module_dir "$1" >/dev/null 2>&1
}

extract_assignment_block()
{
  local details="$1"
  local variable="$2"
  awk -v var="$variable" '
    BEGIN { capture = 0; depth = 0 }
    capture == 0 && $0 ~ ("^[[:space:]]*" var "[[:space:]]*=") {
      capture = 1
    }
    capture == 1 {
      print
      depth += gsub(/\(/, "&") - gsub(/\)/, "&")
      if ($0 !~ /\\[[:space:]]*$/ && depth <= 0) {
        exit
      }
    }
  ' "$details"
}

extract_assignment_lines()
{
  local details="$1"
  awk '
    /^[[:space:]]*[A-Z_][A-Z0-9_]*(\[[0-9]+\])?[[:space:]]*=/ {
      print
    }
  ' "$details"
}

extract_dependency_calls()
{
  local file="$1"
  awk '
    /^[[:space:]]*(depends|requires|module_depends)[[:space:]]+/ {
      print
    }
  ' "$file"
}

_metadata_loader()
{
  cat <<'EOF'
set -e
declare -a __module_depends=()

depends() { __module_depends+=("$1"); }
requires() { __module_depends+=("$1"); }
module_depends() { __module_depends+=("$1"); }
EOF
}

load_module_metadata()
{
  local module="$1"
  local details
  local depends_file
  local deps_snippet
  local assignment_snippet

  details="$(module_file "$module" DETAILS)"
  depends_file="$(module_file "$module" DEPENDS)"
  # shellcheck disable=SC2046
  unset __module_depends VERSION BUILD_DIRECTORY PROFILE $(compgen -v SOURCE || true)
  deps_snippet="$(extract_dependency_calls "$details")"
  if [ -f "$depends_file" ]; then
    deps_snippet="$deps_snippet
$(extract_dependency_calls "$depends_file")"
  fi
  assignment_snippet="$(extract_assignment_lines "$details")"
  eval "$(
    {
      printf '%s\n' "$(_metadata_loader)"
      cat <<EOF
set +u
MODULE="$module"
GNU_URL="https://ftpmirror.gnu.org"
KDE_URL="https://download.kde.org"
GNOME_URL="https://download.gnome.org"
KERNEL_URL="https://cdn.kernel.org"
SFORGE_URL="https://downloads.sourceforge.net/sourceforge"
XFREE86_URL="http://ftp.xfree86.org/pub/XFree86"
XORG_URL="https://www.x.org/releases"
LRESORT_URL="$BOOTSTRAP_LRESORT_URL"
NVIDIA_URL="https://download.nvidia.com/XFree86"
PATCH_URL="http://download.lunar-linux.org/lunar/patches/"
MIRROR_URL="http://download.lunar-linux.org/lunar/mirrors/"
BUILD_DIRECTORY="\${BUILD_DIRECTORY:-$BOOTSTRAP_WORKDIR/modules/$module}"
EOF
      printf '%s\n' "$assignment_snippet"
      printf '%s\n' "$deps_snippet"
      printf '%s\n' 'declare -p __module_depends 2>/dev/null || true'
      printf '%s\n' 'declare -p VERSION 2>/dev/null || true'
      # SOURCE, SOURCEn, their _URL/_URL_FULL mirror lists, their _VFY
      # checksums and SOURCE_DIRECTORY
      cat <<'EOF'
for __var in $(compgen -v SOURCE); do
  if [[ "$__var" =~ ^SOURCE[0-9]*(_URL|_URL_FULL|_VFY)?$ || "$__var" == SOURCE_DIRECTORY ]]; then
    declare -p "$__var"
  fi
done
EOF
      printf '%s\n' 'declare -p BUILD_DIRECTORY 2>/dev/null || true'
      printf '%s\n' 'declare -p PROFILE 2>/dev/null || true'
    } | bash | sed 's/^declare \(-[^ ]*\) /declare -g \1 /'
  )"
}

module_dependencies()
{
  local module="$1"
  local dep

  load_module_metadata "$module"
  for dep in "${__module_depends[@]:-}"; do
    dep="${dep%%:*}"
    dep="${dep%%\?*}"
    dep="${dep%%,*}"
    dep="$(bootstrap_expand_dependency_alias "$dep")"
    [ -n "$dep" ] || continue
    if module_exists "$dep"; then
      printf '%s\n' "$dep"
    fi
  done | sort -u
}

module_versions()
{
  local module="$1"
  load_module_metadata "$module"
  printf '%s\n' "${VERSION:-unknown}"
}

# Print the values of a scalar or array variable, one per line.
_var_values()
{
  local decl

  decl="$(declare -p "$1" 2>/dev/null)" || return 0
  if [[ "$decl" == declare\ -a* ]]; then
    local -n __values="$1"
    printf '%s\n' "${__values[@]}"
  elif [ -n "${!1}" ]; then
    printf '%s\n' "${!1}"
  fi
}

# Turn one SOURCEn_URL entry into the full URL of $source_name.
resolve_source_url()
{
  local raw_url="$1"
  local source_name="$2"

  case "$raw_url" in
    *.tar|*.tar.gz|*.tgz|*.tar.bz2|*.tbz|*.tbz2|*.tar.xz|*.txz|*.tar.lz|*.tar.lzma|*.zip)
      printf '%s\n' "$raw_url"
      ;;
    */"$source_name"|*"$source_name"?*)
      printf '%s\n' "$raw_url"
      ;;
    */)
      printf '%s%s\n' "$raw_url" "$source_name"
      ;;
    *)
      printf '%s/%s\n' "$raw_url" "$source_name"
      ;;
  esac
}

# One line per source: NAME<TAB>VFY<TAB>URL<TAB>URL...
# VFY is the source's checksums (SOURCEn_VFY, separated by spaces), or "-"
# without any: a tab-separated read would drop an empty field.
# Follows lunar's download_module(): SOURCE, SOURCE2, ... up to the first
# unset one. SOURCEn_URL[] lists alternative mirrors for that one file,
# tried in order; SOURCEn_URL_FULL[] is used when there is no SOURCEn_URL.
# LRESORT_URL is appended as the last resort. A source without any URL is
# printed with no URL fields so the caller can report it.
module_source_entries()
{
  local module="$1"
  local n var name url vfy
  local -a urls

  load_module_metadata "$module"

  for (( n = 1; ; n++ )); do
    var=SOURCE
    [ "$n" -eq 1 ] || var="SOURCE$n"
    name="$(_var_values "$var" | head -n 1)"
    if [ -z "$name" ] && [ "$n" -eq 1 ]; then
      name="$(_var_values SOURCE_URL_FULL | head -n 1)"
      name="${name##*/}"
    fi
    [ -n "$name" ] || break

    urls=()
    while read -r url; do
      [ -z "$url" ] || urls+=("$(resolve_source_url "$url" "$name")")
    done < <(_var_values "${var}_URL")
    if [ "${#urls[@]}" -eq 0 ]; then
      while read -r url; do
        [ -z "$url" ] || urls+=("$url")
      done < <(_var_values "${var}_URL_FULL")
    fi
    if [ "${#urls[@]}" -gt 0 ]; then
      urls+=("$BOOTSTRAP_LRESORT_URL/$name")
    fi

    vfy="$(_var_values "${var}_VFY" | tr '\n' ' ')"
    vfy="${vfy% }"
    printf '%s\t%s' "$name" "${vfy:--}"
    if [ "${#urls[@]}" -gt 0 ]; then
      printf '\t%s' "${urls[@]}"
    fi
    printf '\n'
  done
}

module_sources()
{
  module_source_entries "$1" | cut -f1
}

module_has_payload_sources()
{
  local module="$1"

  load_module_metadata "$module"
  if declare -p SOURCE >/dev/null 2>&1 || [ -n "${SOURCE_URL_FULL:-}" ] || declare -p SOURCE2 >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

extract_archive()
{
  local archive="$1"
  local dest="$2"

  case "$archive" in
    *.tar.gz|*.tgz) tar -xzf "$archive" -C "$dest" ;;
    *.tar.bz2|*.tbz|*.tbz2) tar -xjf "$archive" -C "$dest" ;;
    *.tar.xz|*.txz) tar -xJf "$archive" -C "$dest" ;;
    *.tar.lz|*.tar.lzma) tar --lzma -xf "$archive" -C "$dest" ;;
    *.tar) tar -xf "$archive" -C "$dest" ;;
    *.zip) unzip -q "$archive" -d "$dest" ;;
    *) return 1 ;;
  esac
}

# Apply a module's patch.d/ and zlocal/_patches/ the same way lunar's
# build-zpatches.plugin does: sorted by basename, hidden files skipped,
# compressed/tarred patches unpacked, -p1 tried before -p0.
# All output goes to stderr so callers can capture stdout.
apply_module_patches()
{
  local module="$1"
  local module_dir="$2"
  local version="$3"
  local src_dir="$4"
  local zpatches="${MOONBASE_ROOT%/*}/zlocal/_patches/$module"
  local -a dirs=()
  local dir fpatch name catcmd tarcmd

  for dir in "$module_dir/patch.d" "$zpatches" "$zpatches/$version"; do
    [ -d "$dir" ] && dirs+=("$dir")
  done
  [ "${#dirs[@]}" -gt 0 ] || return 0

  while read -r fpatch name; do
    bootstrap_log "Applying $name for $module" >&2
    case "$name" in
      *.bz2) catcmd="bzip2 -dc" ;;
      *.gz) catcmd="gzip -dc" ;;
      *.xz|*.lzma) catcmd="xz -dc" ;;
      *) catcmd=cat ;;
    esac
    case "$name" in
      *.tar*) tarcmd="tar x -O" ;;
      *) tarcmd=cat ;;
    esac
    if ! (cd "$src_dir" && $catcmd "$fpatch" | $tarcmd | patch -N -p1 -t >&2) &&
       ! (cd "$src_dir" && $catcmd "$fpatch" | $tarcmd | patch -N -p0 -t >&2); then
      bootstrap_log "Failed to apply $name for $module" >&2
      return 1
    fi
  done < <(find "${dirs[@]}" -maxdepth 1 -type f -name '[^.]*' | sed 's;[^/]*$;& &;' | sort -t ' ' -k 2)
}

# Modules the bootstrap builds without their patches, as a last resort
# when a patch cannot be used for a temporary build. Space separated.
BOOTSTRAP_NO_PATCH_MODULES="${BOOTSTRAP_NO_PATCH_MODULES:-}"

# Apply a module's patch.d/ and zlocal/_patches/ to an unpacked source
# tree, unless the module is in BOOTSTRAP_NO_PATCH_MODULES.
bootstrap_patch_source()
{
  local module="$1"
  local src_dir="$2"

  case " $BOOTSTRAP_NO_PATCH_MODULES " in
    *" $module "*)
      bootstrap_log "Not applying the patches for $module (BOOTSTRAP_NO_PATCH_MODULES)" >&2
      return 0
      ;;
  esac
  apply_module_patches "$module" "$(module_dir "$module")" \
    "$(module_versions "$module")" "$src_dir"
}

# Unpack a module's SOURCE into an empty directory and apply its patches,
# as lin's default_pre_build and patch plugin do, and print the source
# directory. Every bootstrap build gets its source tree from here (or
# bootstrap_unpack_module), so a patch.d in moonbase needs no change here.
# Like lin, SOURCE2 and later are left alone: unpacking or applying those
# is a PRE_BUILD's job, which bootstrap-check-sources looks out for.
bootstrap_prepare_source()
{
  local module="$1"
  local dest="$2"
  local archive src_dir

  archive="$(module_primary_source "$module")" || return 1
  mkdir -p "$dest"
  extract_archive "$archive" "$dest" || return 1
  src_dir="$(find "$dest" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [ -n "$src_dir" ] || return 1
  bootstrap_patch_source "$module" "$src_dir" >&2 || return 1
  printf '%s\n' "$src_dir"
}

module_primary_source()
{
  local module="$1"
  local source

  source="$(module_sources "$module" | head -n 1)"
  [ -n "$source" ] || return 1
  printf '%s\n' "$ISO_SOURCE/spool/$source"
}

target_arch_from_triplet()
{
  case "${1%%-*}" in
    x86_64) echo x86_64 ;;
    i?86) echo i686 ;;
    aarch64|arm64) echo aarch64 ;;
    arm*) echo arm ;;
    *) echo "${1%%-*}" ;;
  esac
}

linux_arch_from_triplet()
{
  case "${1%%-*}" in
    x86_64|i?86) echo x86 ;;
    aarch64|arm64) echo arm64 ;;
    arm*) echo arm ;;
    *) echo "${1%%-*}" ;;
  esac
}

bootstrap_resolve_modules()
{
  local seeds=("$@")
  local module
  local -A seen=()
  local -a ordered=()

  _bootstrap_dfs()
  {
    local mod="$1"
    local dep

    [ -n "$mod" ] || return 0
    if bootstrap_ignore_module "$mod"; then
      return 0
    fi
    if [ "${seen[$mod]:-0}" -eq 1 ]; then
      return 0
    fi
    seen[$mod]=1
    if module_exists "$mod"; then
      while read -r dep; do
        [ -n "$dep" ] || continue
        _bootstrap_dfs "$dep"
      done < <(module_dependencies "$mod")
    fi
    ordered+=("$mod")
  }

  for module in "${seeds[@]}"; do
    _bootstrap_dfs "$module"
  done

  if [ "${#ordered[@]}" -gt 0 ]; then
    printf '%s\n' "${ordered[@]}" | awk 'NF && !seen[$0]++'
  fi
}

bootstrap_write_package_entry()
{
  local module="$1"
  local version="${2:-unknown}"
  local status_dir="$ISO_TARGET/var/state/lunar"

  mkdir -p "$status_dir"
  touch "$status_dir/packages" "$status_dir/packages.backup"
  if ! grep -q "^$module:" "$status_dir/packages" 2>/dev/null; then
    printf '%s:%s:installed:%s:0KB\n' "$module" "$(date +%Y%m%d)" "$version" >> "$status_dir/packages"
    cp "$status_dir/packages" "$status_dir/packages.backup"
  fi
}

bootstrap_tool()
{
  local tool="$1"
  local target="${BOOTSTRAP_TARGET:-$(bootstrap_default_target)}"

  if [ -x "$BOOTSTRAP_PREFIX/bin/$target-$tool" ]; then
    printf '%s\n' "$BOOTSTRAP_PREFIX/bin/$target-$tool"
  elif [ -x "$BOOTSTRAP_PREFIX/bin/$tool" ]; then
    printf '%s\n' "$BOOTSTRAP_PREFIX/bin/$tool"
  else
    command -v "$target-$tool" 2>/dev/null || command -v "$tool"
  fi
}

bootstrap_env_exports()
{
  cat <<EOF
export BOOTSTRAP_PREFIX=$BOOTSTRAP_PREFIX
export PATH=$BOOTSTRAP_PREFIX/bin:\$PATH
export PKG_CONFIG_PATH=$BOOTSTRAP_PREFIX/lib/pkgconfig:$BOOTSTRAP_PREFIX/lib64/pkgconfig:\${PKG_CONFIG_PATH:-}
export PKG_CONFIG_LIBDIR=$BOOTSTRAP_PREFIX/lib/pkgconfig:$BOOTSTRAP_PREFIX/lib64/pkgconfig
export CC="${BOOTSTRAP_TARGET:-$(bootstrap_default_target)}-gcc --sysroot=$ISO_TARGET"
export CXX="${BOOTSTRAP_TARGET:-$(bootstrap_default_target)}-g++ --sysroot=$ISO_TARGET"
export AR="$(bootstrap_tool ar)"
export AS="$(bootstrap_tool as)"
export LD="$(bootstrap_tool ld)"
export RANLIB="$(bootstrap_tool ranlib)"
export STRIP="$(bootstrap_tool strip)"
export NM="$(bootstrap_tool nm)"
export OBJCOPY="$(bootstrap_tool objcopy)"
export OBJDUMP="$(bootstrap_tool objdump)"
export READELF="$(bootstrap_tool readelf)"
export DEFAULT_PREFIX=/usr
export DOCUMENT_DIRECTORY=/usr/share/doc
export BUILD_DIRECTORY=/usr/src
export ENABLE_LARGEFILE="${ENABLE_LARGEFILE:-n}"
export BIGFILES="${BIGFILES:-}"
export CFLAGS="-O2"
export CXXFLAGS="-O2"
export LDFLAGS=""
export DESTDIR=$ISO_TARGET
export INSTALL_ROOT=$ISO_TARGET
EOF
}
