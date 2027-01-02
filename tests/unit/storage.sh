#!/usr/bin/env bash
# Unit tests of lunar-install/lib/storage.lunar: bash tests/unit/storage.sh
# No root and no devices: the storage commands are functions that log their
# arguments to $T/calls and work on a model of the devices in $T/tree.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
unset LC_ALL
FAILED=0

. "$HERE/../../lunar-install/lib/storage.lunar" || exit 1
. "$HERE/../../lunar-install/lib/luks.lunar" || exit 1

eq()
{ # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" != "$3" ]; then
    printf 'FAIL: %s\n  expected: %q\n  got:      %q\n' "$1" "$2" "$3"
    FAILED=1
  fi
}

# ---------------------------------------------------------------- the model
# tree:   "PARENT NAME TYPE" lines, NAME sits on PARENT
# pv:     "DEV UUID NAME" lines, UUID and NAME of the group on DEV
# lv:     "UUID PATH active|off" lines
# dm:     open device-mapper names that are not in the tree
# fail:   a command line starting with this text fails
# status: what "cryptsetup status" prints
reset()
{
  local f
  for f in calls tree pv lv dm fail status stdin; do : > "$T/$f"; done
}

called()
{
  local IFS=' '
  echo "$*" >> "$T/calls"
  if [ -s "$T/fail" ] && [[ "$*" == "$(cat "$T/fail")"* ]]; then
    echo "simulated failure of $1" >&2
    return "${FAIL_STATUS:-1}"
  fi
}

node_of()
{ # /dev/VG/LV as the name of its node
  local vg lv
  case $1 in
    /dev/mapper/*) echo "$1" ;;
    /dev/*/*)
      vg=${1#/dev/} lv=${1##*/}
      vg=${vg%/*}
      echo "/dev/mapper/${vg//-/--}-${lv//-/--}" ;;
    *) echo "$1" ;;
  esac
}

type_of()
{
  local t
  t=$(awk -v n="$1" '$2 == n { print $3; exit }' "$T/tree")
  echo "${t:-disk}"
}

walk()
{ # up|down NODE
  local p n t
  echo "$2 $(type_of "$2")"
  while IFS=' ' read -r p n t; do
    if [ "$1" = up ]; then
      [ "$p" != "$2" ] || walk up "$n"
    else
      [ "$n" != "$2" ] || walk down "$p"
    fi
  done < "$T/tree"
}

has_children() { grep -q "^$1 " "$T/tree"; }
forget() { awk -v n="$1" '$2 != n' "$T/tree" > "$T/new"; mv "$T/new" "$T/tree"; }
calls() { cat "$T/calls"; }
left() { awk '$3 == "crypt" || $3 == "lvm" { print $2 }' "$T/tree"; }

lsblk()
{
  local dev dir=up
  dev=$(node_of "${*: -1}")
  [[ $1 != *s* ]] || dir=down
  grep -qF -- "$dev " "$T/tree" || { echo "lsblk: $dev: not a block device" >&2; return 32; }
  walk $dir "$dev"
}

pvs()
{
  local f=2
  [[ $* != *vg_name* ]] || f=3
  awk -v d="${*: -1}" -v f=$f '$1 == d { print "  " $f; ok = 1 } END { exit !ok }' "$T/pv"
}

# the group in "-S vg_uuid=UUID"; a name is refused, two groups can share it
selected()
{
  local sel=${*: -1}
  [[ $* == *-S* && $sel == vg_uuid=?* ]] || { echo "no group UUID in: $*" >&2; return 1; }
  sel=${sel#vg_uuid=}
  echo "${sel%% *}"
}

lvs()
{
  local id
  id=$(selected "$@") || return 5
  awk -v g="$id" '$1 == g && $3 == "active" { print "  " $2 }' "$T/lv"
}

vgs() { selected "$@" > /dev/null || return 5; echo "  ${MISSING:-0}"; }

vgchange()
{
  local lv id
  id=$(selected "$@") || return 5
  called vgchange "$@" || return
  [ "$1" = -an ] || return 0
  for lv in $(lvs -S "vg_uuid=$id" | tr -d ' '); do
    ! has_children "$(node_of "$lv")" || { echo "$lv is in use" >&2; return 5; }
  done
  for lv in $(lvs -S "vg_uuid=$id" | tr -d ' '); do forget "$(node_of "$lv")"; done
  awk -v g="$id" '{ if ($1 == g) $3 = "off"; print }' "$T/lv" > "$T/new"
  mv "$T/new" "$T/lv"
}

dmsetup()
{
  [ "$1" = info ] || return 9
  grep -qxF -- "$2" "$T/dm" || grep -qF " /dev/mapper/$2 " "$T/tree"
}

cryptsetup()
{
  case $1 in
    status) cat "$T/status"; [ -s "$T/status" ]; return ;;
    luksFormat | open) od -An -c > "$T/stdin" ;;
  esac
  called cryptsetup "$@" || return
  if [ "$1" = close ]; then
    ! has_children "/dev/mapper/$2" || { echo "Device $2 is still in use." >&2; return 5; }
    forget "/dev/mapper/$2"
  fi
}

wipefs() { called wipefs "$@" && echo "bytes were erased"; }
udevadm() { return 1; }

# ---------------------------------------------------------------- formulas
reset
EFI_FIRMWARE_DIR=$T
uefi_boot; eq "uefi_boot with the directory" 0 $?
EFI_FIRMWARE_DIR=$T/calls
uefi_boot; eq "uefi_boot with a file" 1 $?
EFI_FIRMWARE_DIR=$T/none
uefi_boot; eq "uefi_boot without the directory" 1 $?

MEMINFO=$T/meminfo
while IFS=' ' read -r mem disk swap avail def; do
  printf 'MemTotal:       %s kB\nMemFree:        1 kB\n' "$mem" > "$MEMINFO"
  eq "swap of $disk MB with $mem kB" "$swap" "$(storage_swap_mb "$disk")"
  eq "available of $disk MB, swap $swap" "$avail" "$(storage_available_gb "$disk" "$swap")"
  eq "root default of $avail GB" "$def" "$(storage_root_default "$avail")"
done << 'ROWS'
8000000 244198 16128 222 111
8388608 244198 16896 221 110
8388609 244198 10496 227 113
16300000 244198 18432 219 109
2000000 10240 1024 8 8
2000000 1024 102 0 0
2000000 100 10 0 0
2000000 35333 3533 30 20
ROWS
eq "root default of 20 GB" 20 "$(storage_root_default 20)"
eq "root default of 41 GB" 20 "$(storage_root_default 41)"
eq "root default of 42 GB" 21 "$(storage_root_default 42)"

# -------------------------------------------------------------- validators
SHORT='Use at least 8 characters.'
CHARS='Use only unaccented letters, digits, spaces and symbols.'
NAME='Use a letter first, then letters, digits or _, 32 characters at most.'
a32=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
for loc in '' C C.UTF-8 en_US.UTF-8 sv_SE.UTF-8; do
  # bash warns about a locale the host doesn't have
  [ -z "$( (export LC_ALL="$loc") 2>&1)" ] || continue
  if [ -n "$loc" ]; then export LC_ALL="$loc"; else unset LC_ALL; fi
  for text in lunar123 ' My pass 1 ' '        ' '!"#$%&()*+,-./:;<=>?@[\]^_`{|}~'"'"; do
    eq "[$loc] passphrase <$text>" "" "$(passphrase_problem "$text")"
  done
  for text in lunar12 '' '~'; do
    eq "[$loc] passphrase <$text>" "$SHORT" "$(passphrase_problem "$text")"
  done
  for text in lösenord1 ö $'tab\tinside' $'line\nbreak' $'delete\177\177\177' $'\xf6latin1xx'; do
    eq "[$loc] passphrase <$text>" "$CHARS" "$(passphrase_problem "$text")"
  done
  for text in data_1 Home z "$a32"; do
    eq "[$loc] name <$text>" "" "$(lvm_name_problem "$text")"
  done
  for text in "${a32}a" lunar-vg 1data _data 'my group' '' å dåta $'a\nb' $'a\n'; do
    eq "[$loc] name <$text>" "$NAME" "$(lvm_name_problem "$text")"
  done
  for text in root my-lv _a .b +c 1 x.y+z-; do
    eq "[$loc] existing volume <$text>" 0 "$(storage_name_ok "$text"; echo $?)"
  done
  for text in '' -a --file 'a b' 'x$(id)' 'x`id`' 'a"b' 'a;b' 'a:b' 'a\b' 'a/b' å $'a\nb' $'a\n'; do
    eq "[$loc] existing volume <$text>" 1 "$(storage_name_ok "$text"; echo $?)"
  done
  passphrase_problem ö > /dev/null
  eq "LC_ALL after the check" "$loc" "$LC_ALL"
done
unset LC_ALL

# --------------------------------------------------------------- the stack
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda /dev/sda3 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/my--vg-my--lv lvm
/dev/sda2 /dev/mapper/my--vg-my--lv lvm
/dev/sda3 /dev/md0 raid1
/dev/sdb /dev/md0 raid1
/dev/md0 /dev/mapper/data-d_1 lvm
/dev/mapper/data-d_1 /dev/mapper/crypt1 crypt
TREE
eq "stack of a group over two partitions" \
  $'/dev/my-vg/my-lv\tlvm\n/dev/mapper/crypt0\tcrypt\n/dev/sda1\tpart\n/dev/sda2\tpart\n/dev/sda\tdisk' \
  "$(storage_stack /dev/my-vg/my-lv)"
eq "stack on RAID" \
  $'/dev/mapper/crypt1\tcrypt\n/dev/data/d_1\tlvm\n/dev/md0\traid1\n/dev/sda3\tpart\n/dev/sda\tdisk\n/dev/sdb\tdisk' \
  "$(storage_stack /dev/mapper/crypt1)"
eq "stack of a partition" $'/dev/sda2\tpart\n/dev/sda\tdisk' "$(storage_stack /dev/sda2)"
storage_stack /dev/none > /dev/null 2>&1; eq "stack of no device fails" 1 $?
storage_stack '' > /dev/null 2>&1; eq "stack of nothing fails" 1 $?

device_name()
{ # DEV [MISSING]: every node exists but MISSING
  local MISSING=$2
  (
    function [
    {
      if builtin [ "$1" == -b ]; then
        builtin [ -n "$2" ] && builtin [ "$2" != "$MISSING" ]
      else
        builtin [ "$@"
      fi
    }
    storage_device_name "$1"
  )
}
eq "name of a volume" /dev/my-vg/my-lv "$(device_name /dev/mapper/my--vg-my--lv)"
eq "name of LUKS" /dev/mapper/crypt1 "$(device_name /dev/mapper/crypt1)"
eq "name of a partition" /dev/sda2 "$(device_name /dev/sda2)"
eq "name of a device lsblk doesn't know" /dev/none "$(device_name /dev/none)"
eq "name of a volume without a node" /dev/mapper/my--vg-my--lv \
  "$(device_name /dev/mapper/my--vg-my--lv /dev/my-vg/my-lv)"

# -------------------------------------------------------------------- LUKS
reset
out=$(printf %s ' My pass 1 ' | luks_format /dev/sda1 2> /dev/null)
eq "luks_format" 0 $?
eq "luks_format prints nothing on stdout" "" "$out"
eq "luks_format: commands" \
  $'wipefs -a /dev/sda1\ncryptsetup luksFormat -q --type luks2 --key-file=- /dev/sda1' "$(calls)"
eq "luks_format: passphrase" "$(printf %s ' My pass 1 ' | od -An -c)" "$(cat "$T/stdin")"

reset
echo wipefs > "$T/fail"
printf %s lunar123 | luks_format /dev/sda1 2> /dev/null; eq "luks_format: wipefs fails" 1 $?
eq "luks_format: nothing after a failed wipefs" 'wipefs -a /dev/sda1' "$(calls)"

reset
echo 'cryptsetup luksFormat' > "$T/fail"
err=$(printf %s lunar123 | luks_format /dev/sda1 2>&1 > /dev/null); eq "luks_format fails" 1 $?
eq "luks_format: the error is shown" $'bytes were erased\nsimulated failure of cryptsetup' "$err"

reset
eq "first name" crypt0 "$(printf %s lunar123 | luks_open /dev/sda1 2> /dev/null)"
eq "luks_open: commands" 'cryptsetup open --type luks --key-file=- /dev/sda1 crypt0' "$(calls)"
eq "luks_open: passphrase" "$(printf %s lunar123 | od -An -c)" "$(cat "$T/stdin")"
printf 'crypt0\ncrypt2\ncrypt10\n' > "$T/dm"
eq "lowest free name" crypt1 "$(printf %s lunar123 | luks_open /dev/sda1 2> /dev/null)"
printf 'crypt1\nlunar-crypt0\n' > "$T/dm"
eq "crypt0 is free again" crypt0 "$(printf %s lunar123 | luks_open /dev/sda1 2> /dev/null)"
# a closed one that an array still names isn't free, also as a spare
RAIDARRAYS=( md0:1:/dev/sda9,/dev/mapper/crypt0:/dev/mapper/crypt1 md1:1:/dev/mapper/crypt20: )
eq "names in a RAID record" crypt2 "$(printf %s lunar123 | luks_open /dev/sda1 2> /dev/null)"
RAIDARRAYS=()

reset
echo 'cryptsetup open' > "$T/fail"
FAIL_STATUS=2
out=$(printf %s wrongpass | luks_open /dev/sda1 2> /dev/null); eq "wrong passphrase: status" 2 $?
unset FAIL_STATUS
eq "wrong passphrase: no name" "" "$out"

# a group on the opened device
reset
echo '/dev/mapper/crypt0 u1 lunar' > "$T/pv"
printf %s lunar123 | luks_open /dev/sda1 > /dev/null 2>&1
eq "the group is activated" 'vgchange -ay -S vg_uuid=u1' "$(tail -n 1 "$T/calls")"
: > "$T/calls"
MISSING=1
err=$(printf %s lunar123 | luks_open /dev/sda1 2>&1 > /dev/null); eq "open below an incomplete group" 0 $?
unset MISSING
eq "an incomplete group: message" \
  'Volume group lunar is incomplete, its volumes were not activated.' "$err"
eq "an incomplete group is not activated" "" "$(grep vgchange "$T/calls")"
# the query fails: the number of missing disks is unknown
: > "$T/calls"
err=$(vgs() { return 5; }; printf %s lunar123 | luks_open /dev/sda1 2>&1 > /dev/null)
eq "the group can't be read: status" 0 $?
eq "the group can't be read: message" \
  'Not all volumes of volume group lunar could be activated.' "$err"
eq "the group can't be read: not activated" "" "$(grep vgchange "$T/calls")"
echo 'vgchange -ay' > "$T/fail"
out=$(printf %s lunar123 | luks_open /dev/sda1 2> "$T/err"); eq "the activation fails: status" 0 $?
eq "the activation fails: name" crypt0 "$out"
eq "the activation fails: message" \
  $'simulated failure of vgchange\nNot all volumes of volume group lunar could be activated.' \
  "$(cat "$T/err")"
eq "UUID of the group on a device" u1 "$(lvm_group_of /dev/mapper/crypt0)"
eq "name of the group on a device" lunar "$(lvm_group_of /dev/mapper/crypt0 vg_name)"
eq "no group on a device" "" "$(lvm_group_of /dev/sda1)"

reset
luks_close crypt0; eq "luks_close" 0 $?
eq "luks_close: commands" 'cryptsetup close crypt0' "$(calls)"

crypt_status()
{
  printf '/dev/mapper/crypt0 is active.\n  type:    LUKS2\n  device:  %s\n  loop:    /x\n' "$1" > "$T/status"
}
reset
crypt_status /dev/mapper/my--vg-my--lv
luks_erase crypt0 2> /dev/null; eq "luks_erase" 0 $?
eq "luks_erase: commands" \
  $'cryptsetup close crypt0\ncryptsetup isLuks /dev/mapper/my--vg-my--lv\ncryptsetup erase -q /dev/mapper/my--vg-my--lv\nwipefs -a /dev/mapper/my--vg-my--lv' \
  "$(calls)"
for dev in '' '(null)'; do
  reset
  crypt_status "$dev"
  luks_erase crypt0 2> /dev/null; eq "luks_erase, device <$dev>: fails" 1 $?
  eq "luks_erase, device <$dev>: does nothing" "" "$(calls)"
done
for step in close erase; do
  reset
  crypt_status /dev/sda1
  echo "cryptsetup $step" > "$T/fail"
  luks_erase crypt0 2> /dev/null; eq "luks_erase, $step fails: status" 1 $?
  eq "luks_erase, $step fails: the last command" "cryptsetup $step" \
    "$(tail -n 1 "$T/calls" | cut -d' ' -f1,2)"
done
for f in luks_format luks_open luks_close luks_erase storage_close_disk; do
  reset
  crypt_status /dev/sda1
  $f '' < /dev/null > /dev/null 2>&1; eq "$f without a name fails" 1 $?
  eq "$f without a name does nothing" "" "$(calls)"
done

# ----------------------------------------------------------------- closing
reset
printf '%s\n' '/dev/sda /dev/sda1 part' '/dev/sda /dev/sda2 part' > "$T/tree"
storage_close_disk /dev/sda; eq "nothing in use" 0 $?
eq "nothing in use: commands" "" "$(calls)"
storage_close_disk /dev/none 2> /dev/null; eq "no such disk" 1 $?

# LVM on LUKS
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/lunar-root lvm
/dev/mapper/crypt0 /dev/mapper/lunar-home lvm
TREE
echo '/dev/mapper/crypt0 u1 lunar' > "$T/pv"
printf 'u1 /dev/lunar/root active\nu1 /dev/lunar/home active\nu1 /dev/lunar/off off\n' > "$T/lv"
storage_close_disk /dev/sda 2> /dev/null; eq "LVM on LUKS" 0 $?
eq "LVM on LUKS: order" $'vgchange -an -S vg_uuid=u1\ncryptsetup close crypt0' "$(calls)"

# LUKS on a volume on LUKS, names with hyphens
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/my--vg-my--lv lvm
/dev/mapper/my--vg-my--lv /dev/mapper/crypt1 crypt
TREE
echo '/dev/mapper/crypt0 u1 my-vg' > "$T/pv"
echo 'u1 /dev/my-vg/my-lv active' > "$T/lv"
storage_close_disk /dev/sda 2> /dev/null; eq "LUKS on LVM on LUKS" 0 $?
eq "LUKS on LVM on LUKS: order" \
  $'cryptsetup close crypt1\nvgchange -an -S vg_uuid=u1\ncryptsetup close crypt0' "$(calls)"

# md on two partitions of the disk; the array itself stays
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda1 /dev/md0 raid1
/dev/sda2 /dev/md0 raid1
/dev/md0 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/lunar-root lvm
TREE
echo '/dev/mapper/crypt0 u1 lunar' > "$T/pv"
echo 'u1 /dev/lunar/root active' > "$T/lv"
storage_close_disk /dev/sda 2> /dev/null; eq "on RAID" 0 $?
eq "on RAID: order" $'vgchange -an -S vg_uuid=u1\ncryptsetup close crypt0' "$(calls)"

# a group that also spans sdb, with LUKS on a volume that is wholly on sdb;
# crypt0 is closed with the group, before its own turn comes
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda1 /dev/mapper/data-a lvm
/dev/mapper/data-a /dev/mapper/crypt0 crypt
/dev/sda2 /dev/mapper/data-b lvm
/dev/sdb /dev/mapper/data-c lvm
/dev/mapper/data-c /dev/mapper/crypt1 crypt
/dev/sdb /dev/sdb9 part
/dev/sdb9 /dev/mapper/crypt7 crypt
TREE
printf '/dev/sda1 u1 data\n/dev/sda2 u1 data\n/dev/sdb u1 data\n' > "$T/pv"
printf 'u1 /dev/data/a active\nu1 /dev/data/b active\nu1 /dev/data/c active\n' > "$T/lv"
storage_close_disk /dev/sda 2> /dev/null; eq "group over two disks" 0 $?
eq "group over two disks: only crypt7 stays" /dev/mapper/crypt7 "$(left)"

# one group over two LUKS devices of the disk: deactivated once, before both
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/sda2 /dev/mapper/crypt1 crypt
/dev/mapper/crypt0 /dev/mapper/lunar-root lvm
/dev/mapper/crypt1 /dev/mapper/lunar-root lvm
/dev/mapper/crypt1 /dev/mapper/lunar-home lvm
TREE
printf '/dev/mapper/crypt0 u1 lunar\n/dev/mapper/crypt1 u1 lunar\n' > "$T/pv"
printf 'u1 /dev/lunar/root active\nu1 /dev/lunar/home active\n' > "$T/lv"
storage_close_disk /dev/sda 2> /dev/null; eq "group over two LUKS devices" 0 $?
eq "group over two LUKS devices: order" \
  $'vgchange -an -S vg_uuid=u1\ncryptsetup close crypt1\ncryptsetup close crypt0' "$(calls)"

# a group without active volumes is left alone
reset
printf '%s\n' '/dev/sda /dev/sda1 part' '/dev/sda1 /dev/mapper/crypt0 crypt' > "$T/tree"
echo '/dev/mapper/crypt0 u1 lunar' > "$T/pv"
echo 'u1 /dev/lunar/root off' > "$T/lv"
storage_close_disk /dev/sda 2> /dev/null; eq "inactive group" 0 $?
eq "inactive group: commands" 'cryptsetup close crypt0' "$(calls)"

# two groups called lunar; root of the one on sdb could not be activated
for disk in sda sdb; do
  reset
  cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/lunar-root lvm
/dev/sdb /dev/sdb1 part
/dev/sdb1 /dev/mapper/crypt1 crypt
/dev/mapper/crypt1 /dev/mapper/lunar-home lvm
TREE
  printf '/dev/mapper/crypt0 u1 lunar\n/dev/mapper/crypt1 u2 lunar\n' > "$T/pv"
  printf 'u1 /dev/lunar/root active\nu2 /dev/lunar/root off\nu2 /dev/lunar/home active\n' > "$T/lv"
  storage_close_disk /dev/$disk 2> /dev/null; eq "two groups called lunar, $disk" 0 $?
  if [ $disk = sda ]; then
    eq "two groups called lunar, sda: commands" \
      $'vgchange -an -S vg_uuid=u1\ncryptsetup close crypt0' "$(calls)"
    eq "two groups called lunar, sda: what is left" \
      $'/dev/mapper/crypt1\n/dev/mapper/lunar-home' "$(left)"
  else
    eq "two groups called lunar, sdb: commands" \
      $'vgchange -an -S vg_uuid=u2\ncryptsetup close crypt1' "$(calls)"
    eq "two groups called lunar, sdb: what is left" \
      $'/dev/mapper/crypt0\n/dev/mapper/lunar-root' "$(left)"
  fi
done

# a group with a disk on one of its own volumes, and a volume on that disk:
# it ends (FUNCNEST stops it if not) and doesn't pass for closed
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/lunar-home lvm
/dev/mapper/lunar-home /dev/mapper/crypt1 crypt
/dev/mapper/crypt1 /dev/mapper/lunar-root lvm
TREE
printf '/dev/sda1 u1 lunar\n/dev/mapper/crypt1 u1 lunar\n' > "$T/pv"
printf 'u1 /dev/lunar/home active\nu1 /dev/lunar/root active\n' > "$T/lv"
err=$(FUNCNEST=30; storage_close_disk /dev/sda 2>&1); eq "group on itself" 1 $?
eq "group on itself: no endless recursion" "" "$(grep -i 'nesting' <<< "$err")"
eq "group on itself: deactivated once" 1 "$(grep -c '^vgchange -an' "$T/calls")"

# one of two is in use: the other is closed all the same
reset
cat > "$T/tree" << 'TREE'
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/sda2 /dev/mapper/crypt1 crypt
TREE
echo 'cryptsetup close crypt1' > "$T/fail"
err=$(storage_close_disk /dev/sda 2>&1 > /dev/null); eq "crypt1 is in use" 1 $?
eq "crypt1 is in use: the error is shown" 'simulated failure of cryptsetup' "$err"
eq "crypt1 is in use: what is left" /dev/mapper/crypt1 "$(left)"

# a volume whose group LVM doesn't report must not pass for closed
reset
printf '%s\n' '/dev/sda /dev/sda1 part' '/dev/sda1 /dev/mapper/lunar-root lvm' > "$T/tree"
err=$(storage_close_disk /dev/sda 2>&1); eq "unknown group" 1 $?
eq "unknown group: message" '/dev/mapper/lunar-root is still open.' "$err"

# --------------------------------------------------------- storage_content
# blkid knows one signature, or prints nothing and fails; wipefs lists all
content()
( # BLKID WIPEFS...
  BLKID=$1
  shift
  WIPEFS=( "$@" )
  blkid() { local IFS=' '; echo "blkid $*" >> "$T/content"; [ -n "$BLKID" ] || return "${STATUS:-2}"; echo "$BLKID"; }
  wipefs() { local IFS=' '; echo "wipefs $*" >> "$T/content"; [ ${#WIPEFS[@]} == 0 ] || printf '%s\n' "${WIPEFS[@]}"; }
  : > "$T/content"
  storage_content /dev/sdx1
)
eq "content: one filesystem" ext4 "$(content ext4 vfat ext4)"
eq "content: blkid is enough" "blkid -p -s TYPE -o value /dev/sdx1" "$(cat "$T/content")"
eq "content: RAID member" linux_raid_member "$(content linux_raid_member linux_raid_member)"
eq "content: empty" "" "$(content '')"
eq "content: only reads" "blkid -p -s TYPE -o value /dev/sdx1
wipefs -n --noheadings -O TYPE /dev/sdx1" "$(cat "$T/content")"
eq "content: conflicting filesystems, one line" vfat "$(content '' vfat vfat ext4)"
eq "content: filesystem over LUKS" ext4 "$(content '' crypto_LUKS crypto_LUKS ext4)"
eq "content: filesystem over a partition table" ext4 "$(content '' PMBR gpt gpt dos ext4)"
# blkid isn't silent about LUKS with a filesystem in it
eq "content: filesystem over LUKS that blkid names" ext4 "$(content crypto_LUKS crypto_LUKS ext4)"
eq "content: LUKS that only blkid finds" crypto_LUKS "$(content crypto_LUKS)"
eq "content: LUKS over a partition table" crypto_LUKS "$(content '' dos crypto_LUKS)"
eq "content: only LUKS, one line" crypto_LUKS "$(content '' crypto_LUKS crypto_LUKS)"
# blkid succeeds without a type then
eq "content: only a partition table" dos "$(STATUS=0; content '' dos)"
: > "$T/content"
eq "content: no device" "" "$(storage_content '' 2> /dev/null)"

[ $FAILED = 0 ] && echo "PASS"
exit $FAILED
