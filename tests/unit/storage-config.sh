#!/usr/bin/env bash
# Unit tests of lunar-install/lib/storage_config.lunar:
# bash tests/unit/storage-config.sh
# No root and no devices: lsblk, cryptsetup, lvs and mdadm are functions that
# answer from files in $T.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
FAILED=0
TARGET=$T/target
MDSTAT=$T/mdstat
CRYPTTAB=$TARGET/etc/crypttab
STORAGE=$TARGET/etc/dracut.conf.d/02-storage.conf
RAID=$TARGET/etc/dracut.conf.d/02-raid.conf
MDADM=$TARGET/etc/mdadm.conf

. "$HERE/../../lunar-install/lib/storage.lunar" || exit 1
. "$HERE/../../lunar-install/lib/storage_config.lunar" || exit 1

eq()
{ # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" != "$3" ]; then
    printf 'FAIL: %s\n  expected: %q\n  got:      %q\n' "$1" "$2" "$3"
    FAILED=1
  fi
}

# ---------------------------------------------------------------- the model
# stacks/NAME: what "lsblk -rnpso NAME,TYPE" prints for a device, with the
# slashes of its name as _
# notrim: disks without TRIM; nouuid: LUKS devices without a readable UUID
# lvs: the volumes LVM lists
stack()
{ # DEV LINE...
  local dev=${1//\//_}
  shift
  printf '%s\n' "$@" > "$T/stacks/$dev"
}

lsblk()
{
  local dev=${*: -1}
  if [[ $* == *DISC-MAX* ]]; then
    if grep -qxF -- "$dev" "$T/notrim"; then echo "           0"; else echo "  2147450880"; fi
    return
  fi
  [ -f "$T/stacks/${dev//\//_}" ] || { echo "lsblk: $dev: not a block device" >&2; return 32; }
  cat "$T/stacks/${dev//\//_}"
}

cryptsetup()
{
  [ "$1" = luksUUID ] || return 9
  if grep -qxF -- "$2" "$T/nouuid"; then
    echo "Device $2 is not a valid LUKS device." >&2
    return 1
  fi
  echo "uuid-of-${2##*/}"
}

lvs() { sed 's/^/  /' "$T/lvs"; }
mdadm() { [ "$*" = "--detail${IFS:0:1}--scan" ] && cat "$T/arrays"; }

reset()
{
  rm -rf "${T:?}/stacks" "${TARGET:?}"
  mkdir -p "$T/stacks" "$TARGET/etc/dracut.conf.d"
  : > "$T/notrim"
  : > "$T/nouuid"
  printf '%s\n' /dev/lunar/root /dev/lunar/usr /dev/lunar/home /dev/lunar/swap /dev/my-vg/my-lv > "$T/lvs"
  printf 'Personalities : [raid1]\nmd0 : active raid1 sdb2[1] sda2[0]\n' > "$MDSTAT"
  printf 'ARRAY /dev/md0 metadata=1.2 UUID=aa:bb:cc:dd\nARRAY /dev/md1 metadata=1.2 name=x:1 UUID=11:22:33:44\n' > "$T/arrays"
  SWAPFILE=
  stack /dev/sda1 "/dev/sda1 part" "/dev/sda disk"
  stack /dev/sda2 "/dev/sda2 part" "/dev/sda disk"
  stack /dev/md0 "/dev/md0 raid1" "/dev/sda2 part" "/dev/sda disk" "/dev/sdb2 part" "/dev/sdb disk"
  stack /dev/md0p1 "/dev/md0p1 part" "/dev/md0 raid1" "/dev/sda2 part" "/dev/sda disk"
  local n
  for n in 0 1 2 10; do
    stack /dev/mapper/crypt$n "/dev/mapper/crypt$n crypt" "/dev/sdc$n part" "/dev/sdc disk"
  done
  for n in root usr home swap; do
    stack /dev/lunar/$n "/dev/mapper/lunar-$n lvm" "/dev/sdd1 part" "/dev/sdd disk"
  done
}

# select_ DEV MNT [DEV MNT ...]
select_()
{
  PARTITIONS=()
  while [ $# -gt 0 ]; do
    if [ "$2" = swap ]; then
      PARTITIONS+=( "$1:swap:swap:defaults:0::-f:yes" )
    else
      PARTITIONS+=( "$1:$2:ext4:defaults:1::-F:yes" )
    fi
    shift 2
  done
}

# a run that must succeed without a word
write_()
{ # DESCRIPTION
  local out
  out=$(storage_write_config 2>&1)
  eq "$1: status" 0 $?
  eq "$1: output" "" "$out"
}

content() { cat "$1" 2> /dev/null || echo "(none)"; }
lines() { if [ -e "$1" ]; then grep -v '^#' "$1"; else echo "(none)"; fi; }

CRYPT_MODULES='add_dracutmodules+=" crypt systemd-cryptsetup "'
LVM_MODULES='add_dracutmodules+=" lvm "'
BOTH_MODULES='add_dracutmodules+=" crypt systemd-cryptsetup lvm "'
ROOT_LV='kernel_cmdline+=" rd.lvm.lv=lunar/root "'

# ------------------------------------------------------------------- LUKS
reset
select_ /dev/mapper/crypt10 /home /dev/mapper/crypt2 /srv /dev/mapper/crypt0 / /dev/mapper/crypt1 swap
write_ "LUKS"
eq "crypttab, ordered by name" "crypt0 UUID=uuid-of-sdc0 none luks,discard,x-initrd.attach
crypt1 UUID=uuid-of-sdc1 none luks,discard
crypt2 UUID=uuid-of-sdc2 none luks,discard
crypt10 UUID=uuid-of-sdc10 none luks,discard" "$(content "$CRYPTTAB")"
eq "LUKS: dracut" "$CRYPT_MODULES" "$(lines "$STORAGE")"
eq "LUKS: no raid" "(none)(none)" "$(content "$RAID")$(content "$MDADM")"

reset
select_ /dev/sda1 / /dev/mapper/crypt1 /usr
echo /dev/sdc > "$T/notrim"
write_ "LUKS below /usr"
eq "/usr, no TRIM" "crypt1 UUID=uuid-of-sdc1 none luks,x-initrd.attach" "$(content "$CRYPTTAB")"

reset
select_ /dev/sda1 / /dev/mapper/crypt0 /home
write_ "/home on LUKS"
eq "/home only: crypttab" "crypt0 UUID=uuid-of-sdc0 none luks,discard" "$(content "$CRYPTTAB")"
eq "/home only: dracut" "$CRYPT_MODULES" "$(lines "$STORAGE")"

# -------------------------------------------------------------------- LVM
reset
select_ /dev/lunar/usr /usr /dev/lunar/home /home /dev/lunar/root /
write_ "LVM"
eq "LVM: / comes first" "$LVM_MODULES
kernel_cmdline+=\" rd.lvm.lv=lunar/root rd.lvm.lv=lunar/usr \"" "$(lines "$STORAGE")"
eq "LVM: no crypttab" "(none)" "$(content "$CRYPTTAB")"

reset
select_ /dev/sda1 / /dev/lunar/swap swap
write_ "swap on LVM"
eq "only swap on LVM" "$LVM_MODULES" "$(lines "$STORAGE")"

reset
stack /dev/my-vg/my-lv "/dev/mapper/my--vg-my--lv lvm" "/dev/mapper/my--vg-my--lv_rimage_0 lvm" "/dev/sda2 part" "/dev/sda disk"
select_ /dev/my-vg/my-lv /
write_ "a mirrored volume"
eq "hyphens, and no internal volumes" "$LVM_MODULES
kernel_cmdline+=\" rd.lvm.lv=my-vg/my-lv \"" "$(lines "$STORAGE")"

# a group whose name starts with md is no array
reset
echo /dev/mdata/root > "$T/lvs"
stack /dev/mdata/root "/dev/mapper/mdata-root lvm" "/dev/sda2 part" "/dev/sda disk"
select_ /dev/mdata/root /
write_ "group mdata"
eq "group mdata: no raid" "(none)" "$(content "$RAID")"

# ------------------------------------------------------------------- both
reset
stack /dev/lunar/root "/dev/mapper/lunar-root lvm" "/dev/mapper/crypt0 crypt" "/dev/sda2 part" "/dev/sda disk" \
  "/dev/mapper/crypt1 crypt" "/dev/sdb2 part" "/dev/sdb disk"
stack /dev/mapper/crypt0 "/dev/mapper/crypt0 crypt" "/dev/sda2 part" "/dev/sda disk"
stack /dev/mapper/crypt1 "/dev/mapper/crypt1 crypt" "/dev/sdb2 part" "/dev/sdb disk"
echo /dev/sdb > "$T/notrim"
select_ /dev/lunar/root /
write_ "LVM on two LUKS devices"
eq "TRIM depends on the disk below" "crypt0 UUID=uuid-of-sda2 none luks,discard,x-initrd.attach
crypt1 UUID=uuid-of-sdb2 none luks,x-initrd.attach" "$(content "$CRYPTTAB")"
eq "LVM on LUKS: dracut" "$BOTH_MODULES
$ROOT_LV" "$(lines "$STORAGE")"

reset
stack /dev/mapper/crypt0 "/dev/mapper/crypt0 crypt" "/dev/mapper/lunar-root lvm" "/dev/sda2 part" "/dev/sda disk"
select_ /dev/mapper/crypt0 /
write_ "LUKS on LVM"
eq "LUKS on LVM: dracut" "$BOTH_MODULES
$ROOT_LV" "$(lines "$STORAGE")"
eq "LUKS on LVM: crypttab" "crypt0 UUID=uuid-of-root none luks,discard,x-initrd.attach" "$(content "$CRYPTTAB")"

# --------------------------------------------------------------------- md
# what transfer wrote before storage_write_config existed
cat > "$T/old-raid.conf" << 'OLD'
# Enable software raid automatically using dracut.
# --  AUTO-GENERATED FILE DO NOT MODIFY --
kernel_cmdline+=" rd.auto=1 rd.md.uuid=aa:bb:cc:dd rd.md.uuid=11:22:33:44 "
mdadmconf="yes"
# mdadm doesn't load the md driver itself: without it udev can't assemble
# the arrays and the initramfs waits for the root device forever
force_drivers+=" md_mod "
OLD
for dev in /dev/md0 /dev/md0p1; do
  reset
  select_ "$dev" /
  write_ "/ on $dev"
  cmp "$T/old-raid.conf" "$RAID"; eq "/ on $dev: 02-raid.conf as before" 0 $?
  cmp "$T/arrays" "$MDADM"; eq "/ on $dev: mdadm.conf" 0 $?
  eq "/ on $dev: no 02-storage.conf" "(none)" "$(content "$STORAGE")"
done

sed 's/ rd\.auto=1//' "$T/old-raid.conf" > "$T/noauto-raid.conf"
reset
stack /dev/lunar/root "/dev/mapper/lunar-root lvm" "/dev/mapper/crypt0 crypt" "/dev/md0 raid1" \
  "/dev/sda2 part" "/dev/sda disk" "/dev/sdb2 part" "/dev/sdb disk"
stack /dev/mapper/crypt0 "/dev/mapper/crypt0 crypt" "/dev/md0 raid1" \
  "/dev/sda2 part" "/dev/sda disk" "/dev/sdb2 part" "/dev/sdb disk"
select_ /dev/lunar/root /
write_ "LVM on LUKS on md"
cmp "$T/noauto-raid.conf" "$RAID"; eq "LVM on LUKS on md: no rd.auto" 0 $?
eq "LVM on LUKS on md: crypttab" "crypt0 UUID=uuid-of-md0 none luks,discard,x-initrd.attach" "$(content "$CRYPTTAB")"
echo /dev/sdb > "$T/notrim"
write_ "one disk of the array without TRIM"
eq "TRIM needs every disk" "crypt0 UUID=uuid-of-md0 none luks,x-initrd.attach" "$(content "$CRYPTTAB")"

for dev in /dev/mapper/crypt0 /dev/lunar/home; do
  reset
  select_ /dev/md0 / "$dev" /home
  write_ "/ on md, /home on $dev"
  cmp "$T/noauto-raid.conf" "$RAID"; eq "/ on md, /home on $dev: no rd.auto" 0 $?
done

# an array that isn't used
reset
select_ /dev/sda1 /
write_ "plain"
eq "plain: no files" "" "$(find "$TARGET" -type f)"

# -------------------------------------------------------- a repeated run
reset
select_ /dev/md0 / /dev/mapper/crypt0 /home /dev/lunar/usr /usr
write_ "first run"
eq "first run: files" 4 "$(find "$TARGET" -type f | grep -c .)"
select_ /dev/sda1 /
write_ "second run"
eq "nothing stale is left" "" "$(find "$TARGET" -type f)"

echo "# comment of a package" > "$CRYPTTAB"
echo "# comment of a package" > "$MDADM"
write_ "files of packages"
eq "a package's crypttab stays" "# comment of a package" "$(content "$CRYPTTAB")"
eq "a package's mdadm.conf stays" "# comment of a package" "$(content "$MDADM")"
echo "data /dev/sdb1 /root/key luks" > "$CRYPTTAB"
write_ "crypttab of the user"
eq "the user's crypttab stays" "data /dev/sdb1 /root/key luks" "$(content "$CRYPTTAB")"

# ----------------------------------------------------------------- errors
failing()
{ # DESCRIPTION TEXT
  local out
  out=$(storage_write_config 2> /dev/null)
  eq "$1: status" 1 $?
  [[ $out == *"$2"* ]] || eq "$1: message" "$2" "$out"
}
reset
echo /dev/sdc0 > "$T/nouuid"
select_ /dev/mapper/crypt0 / /dev/mapper/crypt1 /home
failing "no LUKS UUID" "/dev/sdc0"
eq "no LUKS UUID: the others are written" "crypt1 UUID=uuid-of-sdc1 none luks,discard" "$(content "$CRYPTTAB")"
eq "no LUKS UUID: dracut" "$CRYPT_MODULES" "$(lines "$STORAGE")"

reset
select_ /dev/sda1 / /dev/gone /home
failing "a missing device" "/dev/gone"

reset
: > "$T/arrays"
select_ /dev/md0 /
failing "mdadm lists nothing" "RAID"

reset
rm -r "$TARGET/etc/dracut.conf.d"
select_ /dev/lunar/root /
failing "no directory" "02-storage.conf"

# ------------------------------------------------------------------- swap
WARNING='Swap is not encrypted, so passwords and keys in memory can end up readable on disk. Continue?'
swap_()
{ # DESCRIPTION EXPECTED SWAPFILE DEV MNT...
  local what=$1 expected=$2
  SWAPFILE=$3
  shift 3
  select_ "$@"
  eq "swap: $what" "$expected" "$(swap_problem 2>&1)"
}
reset
stack /dev/lunar/swap "/dev/mapper/lunar-swap lvm" "/dev/mapper/crypt0 crypt" "/dev/sdc0 part" "/dev/sdc disk"
swap_ "/ encrypted, plain swap" "$WARNING" "" /dev/mapper/crypt0 / /dev/sda2 swap
swap_ "the swap entry first" "$WARNING" "" /dev/sda2 swap /dev/mapper/crypt0 /
swap_ "/home encrypted, file on plain /" "$WARNING" /swapfile /dev/sda1 / /dev/mapper/crypt1 /home
swap_ "/ encrypted, file on it" "" /swapfile /dev/mapper/crypt1 /
swap_ "file on encrypted /home, / plain" "" /home/swapfile /dev/sda1 / /dev/mapper/crypt1 /home
swap_ "file on plain /var, / encrypted" "$WARNING" /var/swapfile /dev/sda1 /var /dev/mapper/crypt1 /
swap_ "/variable is not on /var" "" /variable/swapfile /dev/mapper/crypt1 / /dev/sda1 /var
swap_ "/ and swap in an encrypted group" "" "" /dev/mapper/crypt0 / /dev/lunar/swap swap
swap_ "/ encrypted, no swap" "" "" /dev/mapper/crypt0 /
swap_ "nothing encrypted" "" "" /dev/sda1 / /dev/sda2 swap
swap_ "nothing encrypted, file" "" /swapfile /dev/sda1 /
swap_ "only swap encrypted" "" "" /dev/sda1 / /dev/mapper/crypt0 swap
swap_ "nothing selected" "" ""

[ $FAILED = 0 ] && echo PASS
exit $FAILED
