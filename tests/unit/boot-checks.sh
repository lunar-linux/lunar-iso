#!/usr/bin/env bash
# Unit tests of boot_fs_problem and ask_grub2_disc: bash tests/unit/boot-checks.sh
# No root and no devices: lsblk and the dialogs are functions. $T/tree has the
# output of "lsblk -s" for each device: "DEV NAME TYPE" lines, top first.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
LIB=$HERE/../../lunar-install/lib
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
LOG=$T/log
FAILED=0

for f in storage target bootloader grub2; do
  . "$LIB/$f.lunar" || exit 1
done

eq()
{ # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" != "$3" ]; then
    printf 'FAIL: %s\n  expected: %q\n  got:      %q\n' "$1" "$2" "$3"
    FAILED=1
  fi
}

cat > "$T/tree" << 'TREE'
/dev/sda1 /dev/sda1 part
/dev/sda1 /dev/sda disk
/dev/sdb1 /dev/sdb1 part
/dev/sdb1 /dev/sdb disk
/dev/md0 /dev/md0 raid1
/dev/md0 /dev/sda1 part
/dev/md0 /dev/sda disk
/dev/md0 /dev/sdb1 part
/dev/md0 /dev/sdb disk
/dev/mapper/crypt0 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/sdb2 part
/dev/mapper/crypt0 /dev/sdb disk
/dev/mapper/crypt1 /dev/mapper/crypt1 crypt
/dev/mapper/crypt1 /dev/mapper/plain-vol lvm
/dev/mapper/crypt1 /dev/sdb3 part
/dev/mapper/crypt1 /dev/sdb disk
/dev/plain/root /dev/mapper/plain-root lvm
/dev/plain/root /dev/sda2 part
/dev/plain/root /dev/sda disk
/dev/plain/root /dev/sdb3 part
/dev/plain/root /dev/sdb disk
/dev/lunar/root /dev/mapper/lunar-root lvm
/dev/lunar/root /dev/mapper/crypt0 crypt
/dev/lunar/root /dev/sdb2 part
/dev/lunar/root /dev/sdb disk
/dev/md1 /dev/md1 raid1
/dev/md1 /dev/mapper/crypt0 crypt
/dev/md1 /dev/sdb2 part
/dev/md1 /dev/sdb disk
TREE

lsblk()
{ # -...s... NAME,TYPE DEV
  [[ $1 == -*s* && $2 == NAME,TYPE ]] || return 1
  awk -v d="$3" '$1 == d { print $2 " " $3; ok = 1 } END { exit !ok }' "$T/tree" ||
    { echo "lsblk: $3: not a block device" >&2; return 32; }
}

# select_ LOADER bios|uefi ROOTDEV ROOTFS [BOOTDEV BOOTFS]
select_()
{
  BOOTLOADER=$1
  EFI_FIRMWARE_DIR=$T
  [ "$2" = uefi ] || EFI_FIRMWARE_DIR=$T/none
  ROOT=$3 BOOT=${5:-$3}
  PARTITIONS=( "$3:/:$4:defaults:1::-F:yes" "/dev/sdc1:swap:swap:sw:0::-f:yes" )
  [ -z "$5" ] || PARTITIONS+=( "$5:/boot:$6:defaults:2::-F:yes" )
}

problem()
{ # TEXT LOADER bios|uefi ROOTDEV ROOTFS [BOOTDEV BOOTFS]
  local TEXT=$1 IFS=' '
  shift
  select_ "$@"
  eq "$*" "$TEXT" "$(IFS=$'\t\n'; boot_fs_problem)"
}

FIX="Use a partition for /boot that isn't encrypted or on LVM."
ADD="Add a separate /boot partition that isn't encrypted or on LVM."
BOOT_LUKS="/boot is encrypted, so the boot loader can't read the kernels in it. $FIX"
BOOT_LVM="/boot is on LVM, where the boot loader may not find the kernels. $FIX"
ROOT_LUKS="/ is encrypted, so the boot loader can't read the kernels in /boot. $ADD"
ROOT_LVM="/ is on LVM, where the boot loader may not find the kernels. $ADD"
OLD="can't start a system with / on LVM or encrypted. Pick another boot loader (step L): grub2 and systemd-boot can."

# ---------------------------------------------------------- the table's rows
problem "$BOOT_LUKS" grub2 bios /dev/sda1 ext4 /dev/mapper/crypt0 ext4
problem "$BOOT_LVM" systemd uefi /dev/sda1 ext4 /dev/plain/root vfat
problem "$ROOT_LUKS" grub2 bios /dev/mapper/crypt0 ext4
problem "$ROOT_LVM" grub2 bios /dev/plain/root ext4
for loader in lilo grub; do
  for dev in /dev/mapper/crypt0 /dev/plain/root /dev/lunar/root; do
    problem "$loader $OLD" $loader bios $dev ext4 /dev/sda1 ext4
  done
done

# anywhere in the stack, and LUKS before LVM whichever is on top
for dev in /dev/lunar/root /dev/mapper/crypt1 /dev/md1; do
  problem "$ROOT_LUKS" grub2 bios $dev ext4
  problem "$BOOT_LUKS" grub2 bios /dev/sda1 ext4 $dev ext4
done

# ----------------------------------------------------------------- the order
# /boot before /, /boot before the boot loader, and all before the old checks
problem "$BOOT_LUKS" lilo bios /dev/plain/root ext4 /dev/mapper/crypt0 ext4
problem "$BOOT_LVM" grub bios /dev/mapper/crypt0 ext4 /dev/plain/root ext4
problem "$ROOT_LUKS" lilo bios /dev/mapper/crypt0 ext4
problem "$ROOT_LVM" grub bios /dev/plain/root ext4
problem "$ROOT_LUKS" systemd uefi /dev/mapper/crypt0 ext4
problem "$BOOT_LUKS" grub2 uefi /dev/sda1 ext4 /dev/mapper/crypt0 ext4
problem "$BOOT_LVM" grub2 bios /dev/sda1 ext4 /dev/plain/root jfs

# --------------------------------------------------------------- no problem
for loader in none ""; do
  problem "" "$loader" bios /dev/mapper/crypt0 ext4
  problem "" "$loader" bios /dev/plain/root ext4 /dev/lunar/root ext4
done
select_ none bios /dev/mapper/crypt0 ext4
unset BOOTLOADER
eq "boot loader unset" "" "$(boot_fs_problem)"
problem "" grub2 bios /dev/lunar/root ext4 /dev/sda1 ext4
problem "" grub2 bios /dev/lunar/root jfs /dev/md0 ext4
problem "" systemd uefi /dev/mapper/crypt0 ext4 /dev/sda1 vfat
problem "" lilo bios /dev/sda1 ext4
problem "" grub bios /dev/md0 ext4

# ------------------------------------------------------------ the old checks
UEFI="This computer was started with UEFI, and"
for loader in grub2 systemd; do
  name=${loader/systemd/systemd-boot}
  problem "$UEFI $name needs a separate /boot partition formatted as vfat (the EFI system partition), but no /boot partition is selected." \
    $loader uefi /dev/sda1 ext4
  # also with / on LUKS and a plain /boot
  problem "$UEFI $name needs /boot formatted as vfat (the EFI system partition), but /boot is ext4." \
    $loader uefi /dev/mapper/crypt0 ext4 /dev/sda1 ext4
done
problem "grub2 can't read jfs, the filesystem of /boot. Format /boot as ext4." \
  grub2 bios /dev/lunar/root ext4 /dev/sda1 jfs
problem "grub2 can't read jfs, the filesystem of / (there is no separate /boot). Add a separate ext4 /boot partition, or pick another filesystem for /." \
  grub2 bios /dev/sda1 jfs

# ---------------------------------------------------------- the disk of grub2
DIALOG=menu
# --title T --menu TEXT 0 0 0: seven words before the first tag
menu() { shift 7; printf '%s\n' "$@" > "$T/menu"; echo "$1"; }

suggests()
{ # DISKS ROOTDEV [BOOTDEV]
  select_ grub2 bios "$2" ext4 "$3" ext4
  MBR=
  ask_grub2_disc
  eq "/ on $2, /boot on ${3:-/}: MBR" "$1" "$MBR"
  eq "/ on $2, /boot on ${3:-/}: menu" "$1" "$(head -n 1 "$T/menu")"
}
# / on a partition or md: the disks of /, as before
suggests /dev/sdb /dev/sdb1 /dev/sda1
suggests /dev/sda,/dev/sdb /dev/md0 /dev/sda1
suggests /dev/sda /dev/sda1
# / on LVM or LUKS: the disks of /boot
suggests /dev/sda /dev/plain/root /dev/sda1
suggests /dev/sda /dev/mapper/crypt0 /dev/sda1
suggests /dev/sda /dev/lunar/root /dev/sda1
suggests /dev/sda,/dev/sdb /dev/lunar/root /dev/md0
# no separate /boot: BOOT is ROOT
suggests /dev/sdb /dev/mapper/crypt0
suggests /dev/sda,/dev/sdb /dev/plain/root

# ------------------------------------------------------------------ firmware
eq "firmware tests that bypass uefi_boot" "" \
  "$(grep -n -- '-d /sys/firmware/efi' "$LIB/bootloader.lunar" "$LIB/grub2.lunar")"

[ $FAILED = 0 ] && echo "PASS"
exit $FAILED
