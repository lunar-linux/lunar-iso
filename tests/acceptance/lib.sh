# Sourced by every test: the installer's libraries, fixtures and assertions.
# A test ends with "pass"; any failed assertion prints "FAIL: reason".

: "${ACC_T:?run the tests with tests/acceptance/run.sh}"
REPO=/repo
. "$TESTLIB/cleanup.sh"

for _f in lsblk hdparm localectl cfdisk; do ln -sf "$TESTLIB/fakes/$_f" "$ACC_T/bin/$_f"; done
export PATH="$ACC_T/bin:$PATH"
export EXPECT="$TESTLIB/expect" DLOG="$TESTLIB/dlog"

# ---------------------------------------------------------------- results
t_fail()
{
  printf '\nFAIL: %s\n' "$*"
  { echo "--- dialogs:"; "$DLOG" dump; echo "--- log:"; tail -n 15 "$LOG"; } >&2 2> /dev/null
  exit 1
}

t_pass()
{
  t_dialogs_done
  : > "$ACC_T/passed"
  printf '\nPASS\n'
  exit 0
}

_stopped()
{
  local why
  why=$("$DLOG" done 2>&1)
  t_fail "stopped (too long, or endless questions): $why"
}
trap _stopped TERM INT HUP

# every test removes what it stacked on its loop devices (inner.sh does it
# again, should the trap not run)
trap 't_cleanup_devices >&2' EXIT

t_need()
{
  local f
  for f in "$@"; do
    declare -F "$f" > /dev/null || t_fail "function $f is not defined in lunar-install/lib"
  done
}

t_check()
{ # DESCRIPTION COMMAND...
  local what=$1
  shift
  "$@" > /dev/null 2>&1 || t_fail "$what"
}

t_check_not()
{
  local what=$1
  shift
  ! "$@" > /dev/null 2>&1 || t_fail "$what"
}

t_eq()
{ # DESCRIPTION EXPECTED ACTUAL
  [ "$2" == "$3" ] || t_fail "$1: expected <$2>, got <$3>"
}

t_contains()
{ # DESCRIPTION HAYSTACK NEEDLE
  [[ $2 == *"$3"* ]] || t_fail "$1: <$3> not in <$2>"
}

t_norm()
{
  printf '%s' "$1" | sed 's/\\n/ /g' | tr -s ' \t\n' ' ' | sed 's/^ //; s/ $//'
}

# ---------------------------------------------------------------- dialogs
t_expect() { "$EXPECT" "$@" || t_fail "harness: expect $*"; }
t_dlog() { "$DLOG" "$@"; }

# the questions so far were exactly the expected ones
t_dialogs_done()
{
  local why
  why=$("$DLOG" done 2>&1) || t_fail "$why"
}

# check the last phase and start a new one
t_new_dialogs()
{
  t_dialogs_done
  rm -f "$ACC_T/script" "$ACC_T/state" "$ACC_T/dialog.log"
}

# ---------------------------------------------------------------- disks
t_lvm_conf()
{
  local d accept=''
  for d in $(cat "$ACC_T/disks" 2> /dev/null); do
    accept+="\"a|^$d(p[0-9]+)?\$|\", "
  done
  accept+='"a|^/dev/mapper/|", "a|^/dev/dm-|", "a|^/dev/md100$|", "r|.*|"'
  mkdir -p /etc/lvm
  cat > /etc/lvm/lvm.conf << CONF
devices {
  filter = [ $accept ]
  global_filter = [ $accept ]
  obtain_device_list_from_udev = 0
  use_devicesfile = 0
  write_cache_state = 0
}
activation {
  udev_sync = 0
  udev_rules = 0
  verify_udev_operations = 0
}
backup {
  backup = 0
  archive = 0
}
CONF
}

# mkdisk SIZE_MB [TRIM(1|0)] - a new sparse loop disk; prints its device
t_mkdisk()
{
  local f d n
  f=$(mktemp /work/disk.XXXXXX) && truncate -s "$1"M "$f" || t_fail "harness: no disk file"
  d=$(timeout 20 losetup --find --show --partscan "$f") || t_fail "harness: losetup failed"
  n=${d##*/}
  echo "$d $f" >> "$ACC_T/loops"
  echo "$d" >> "$ACC_T/disks"
  echo "${2:-1}" > "$ACC_T/trim/$n"
  if [ "${2:-1}" = 0 ]; then
    echo 0 > "/sys/block/$n/queue/discard_max_bytes" || t_fail "harness: can't switch TRIM off"
  fi
  t_lvm_conf
  echo "$d"
}

# mkparts DISK SIZE_MiB|rest... - a GPT with these partitions (DISKp1...)
t_mkparts()
{
  local d=$1 s n=0
  shift
  {
    echo 'label: gpt'
    for s in "$@"; do
      if [ "$s" = rest ]; then
        echo 'type=0FC63DAF-8483-4772-8E79-3D69D8477DE4'
      else
        echo "size=${s}MiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4"
      fi
    done
  } | timeout 20 sfdisk --quiet "$d" > /dev/null || t_fail "harness: partitioning $d"
  for s in "$@"; do
    n=$((n + 1))
    [ -b "${d}p$n" ] || t_fail "harness: ${d}p$n did not appear"
  done
}

t_teardown() { t_cleanup_devices >&2; }

FIXPASS=lunar123
# luks_fixture DEV [PASSPHRASE] [NAME] - LUKS2 with cheap key derivation;
# opened as NAME when given
t_luks_fixture()
{
  printf %s "${2:-$FIXPASS}" | timeout 30 cryptsetup luksFormat --type luks2 --batch-mode \
    --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file=- "$1" || t_fail "harness: luksFormat $1"
  [ -z "$3" ] || t_luks_fixture_open "$1" "$3" "${2:-$FIXPASS}"
}

t_luks_fixture_open()
{
  printf %s "${3:-$FIXPASS}" | timeout 30 cryptsetup open --key-file=- "$1" "$2" ||
    t_fail "harness: opening $1"
}

t_vg_fixture() { timeout 30 vgcreate -qq -y "$@" > /dev/null || t_fail "harness: vgcreate $*"; }

# lv_fixture VG NAME SIZE (lvcreate -L)
t_lv_fixture()
{
  timeout 30 lvcreate -qq -y -L "$3" -n "$2" "$1" > /dev/null || t_fail "harness: lvcreate $*"
}

t_ext4_fixture() { timeout 30 mkfs.ext4 -q -F "$1" || t_fail "harness: mkfs.ext4 $1"; }

# a file in the filesystem on DEV, to see later that the data is still there
t_mark_fs()
{
  mkdir -p /work/mnt
  timeout 20 mount "$1" /work/mnt || t_fail "harness: mount $1"
  echo marker-4711 > /work/mnt/marker
  timeout 20 umount /work/mnt
}

t_has_mark()
{
  local r=1
  mkdir -p /work/mnt
  timeout 20 mount -o ro "$1" /work/mnt 2> /dev/null || return 1
  grep -qx marker-4711 /work/mnt/marker 2> /dev/null && r=0
  timeout 20 umount /work/mnt
  return $r
}

t_checksum()
{
  sync
  timeout 20 blockdev --flushbufs "$1"
  timeout 40 sha256sum < "$1" | cut -d' ' -f1
}

t_dm_exists() { timeout 10 dmsetup info "$1" > /dev/null 2>&1; }
t_dm_names() { timeout 10 dmsetup ls 2> /dev/null | awk '!/^No devices/ { print $1 }' | sort | tr '\n' ' '; }
t_no_crypt() { ! t_dm_names | grep -Eq '(^| )crypt[0-9]+ '; }
t_is_luks2() { timeout 10 cryptsetup isLuks --type luks2 "$1"; }
t_opens_with() { printf %s "$2" | timeout 20 cryptsetup open --test-passphrase --key-file=- "$1" 2> /dev/null; }
t_crypt_dev() { timeout 10 cryptsetup status "$1" 2> /dev/null | awk '$1 == "device:" { print $2 }'; }
t_content() { timeout 10 blkid -p -s TYPE -o value "$1" 2> /dev/null; }
t_vg_exists() { timeout 20 vgs "$1" > /dev/null 2>&1; }
t_pvs_of() { timeout 20 vgs --noheadings -o pv_name "$1" 2> /dev/null | tr -d ' ' | sort | tr '\n' ' '; }
t_lvs_of() { timeout 20 lvs --noheadings -o lv_name "$1" 2> /dev/null | tr -d ' ' | sort | tr '\n' ' '; }
t_lv_bytes() { timeout 20 lvs --noheadings --units b --nosuffix -o lv_size "$1" 2> /dev/null | tr -d ' '; }
t_vg_free_bytes() { timeout 20 vgs --noheadings --units b --nosuffix -o vg_free "$1" 2> /dev/null | tr -d ' '; }

# the size as the contract writes it (nice_size)
t_human()
{
  python3 -c 'import sys
b = int(sys.argv[1])
g = b / 1024**3
print("%.1f GB" % g if g >= 0.1 else "%d MB" % round(b / 1024**2))' "$1"
}
t_size_of() { t_human "$(blockdev --getsize64 "$1")"; }

# a PARTITIONS record as step M writes it: rec DEV MNT FS
t_rec()
{
  case $3 in
    swap) echo "$1:swap:swap:defaults:0::-f:yes" ;;
    vfat) echo "$1:$2:vfat:defaults:2::-F32:yes" ;;
    *)    echo "$1:$2:$3:defaults:$([ "$2" = / ] && echo 1 || echo 2)::-F:yes" ;;
  esac
}

t_meminfo() { printf 'MemTotal:       %s kB\nMemFree:        100000 kB\n' "$1" > "$MEMINFO"; }

# faked NAME - the fake in $ACC_T/bin is what runs
t_faked()
{
  hash -r
  [ "$(command -v "$1")" = "$ACC_T/bin/$1" ] || t_fail "harness: the fake $1 is not used"
}

# mkfs that fails (and logs its arguments), in place of the real ones
t_fake_failing_mkfs()
{
  local f
  for f in mkfs mkfs.ext2 mkfs.ext3 mkfs.ext4 mkfs.vfat mkfs.xfs mkfs.btrfs; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/mkfs.log"\necho "%s: simulated failure" >&2\nexit 1\n' \
      "$f" "$ACC_T" "$f" > "$ACC_T/bin/$f"
    chmod +x "$ACC_T/bin/$f"
    t_faked "$f"
  done
}

t_uefi() { mkdir -p "$ACC_T/efi"; EFI_FIRMWARE_DIR=$ACC_T/efi; }
t_bios() { EFI_FIRMWARE_DIR=$ACC_T/no-efi; }

# ---------------------------------------------------------------- installer
export LOG=$ACC_T/install.log
export TARGET=$ACC_T/target
export MEMINFO=$ACC_T/meminfo
export EFI_FIRMWARE_DIR=$ACC_T/no-efi
mkdir -p "$TARGET/etc/dracut.conf.d" "$ACC_T/trim"
: >> "$LOG"
t_meminfo 2000000

set +u
export IFS=$'\t\n'
for _f in "$REPO"/lunar-install/lib/*.lunar; do . "$_f"; done
export DIALOG="$TESTLIB/fakes/dialog
--backtitle
Lunar Linux Installer test
--stdout"
CONFIRM=on
GUIDE=on
DISABLE=on
FSTAB_STYLE=UUID
STEP=3
ARCH=x86_64
PARTITIONS=()
PACKAGES_LIST=$ACC_T/packages
: > "$PACKAGES_LIST"

# ---------------------------------------------------------------- the screens
SENT='If you forget the passphrase, your data cannot be recovered.'
YTITLE='Encrypt a partition or volume'
GTITLE='LVM volume groups'
PW1='Passphrase for the encryption (at least 8 characters):'
PW2='Enter the passphrase again:'

# the Y menu: pick TAG, or "cancel" (Done)
t_e_y() { t_expect menu --title "$YTITLE" --answer "$1"; }
# the G menu
t_e_g() { t_expect menu --title "$GTITLE" --answer "$1" "${@:2}"; }
# the menu of group VG
t_e_group() { t_expect menu --text "Volume group \"$1\" (" --answer "$2" "${@:3}"; }
t_e_pw() { t_expect password --text "$PW1" --answer "$1" "${@:2}"; }
t_e_pw2() { t_expect password --text "$PW2" --answer "$1" "${@:2}"; }
# a message that no criterion gives a text for may follow an action
t_e_any() { t_expect msgbox --optional; }

# every passphrase was asked with --insecure --passwordbox
t_insecure_passwords()
{
  python3 - "$ACC_T/dialog.log" << 'PY' || t_fail "a passphrase box without --insecure"
import json, sys
try:
    boxes = [json.loads(l) for l in open(sys.argv[1])]
except FileNotFoundError:
    boxes = []
sys.exit(any(b['kind'] == 'password' and not b['insecure'] for b in boxes))
PY
}

# the Y/G menu closes with "Done"
t_done_label() { t_eq "cancel label of '$1'" Done "$(t_dlog get cancel_label menu "$1")"; }

# defaultno KIND TEXT - that question defaults to No
t_defaultno() { t_eq "--defaultno on '$1'" 1 "$(t_dlog get defaultno yesno "$1")"; }

# the items of the last list titled or worded TEXT, sorted "tag<TAB>label"
t_items_of() { t_dlog get items menu "$1" | sort; }

# step M: "DEVICE<TAB>DESCRIPTION" lines, sorted
t_targets()
{
  block_devices init
  menu_list_targets | paste - - | sort
}
