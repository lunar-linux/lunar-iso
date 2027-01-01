#!/usr/bin/env bash
# Unit tests of the device list: bash tests/unit/device-list.sh
# (block_devices.lunar, and nice_size and determine_mount_opts of
# filesystems.lunar). No root and no devices: the storage commands are
# functions that log their arguments to $T/calls and read a model in $T.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
unset LC_ALL
FAILED=0

for lib in dialogs storage block_devices discs filesystems luks lvm partitions; do
  . "$HERE/../../lunar-install/lib/$lib.lunar" || exit 1
done

eq()
{ # DESCRIPTION EXPECTED ACTUAL
  if [ "$2" != "$3" ]; then
    printf 'FAIL: %s\n  expected: %q\n  got:      %q\n' "$1" "$2" "$3"
    FAILED=1
  fi
}

# ---------------------------------------------------------------- the model
# tree:   "PARENT NAME TYPE" lines, NAME sits on PARENT, "-" for a disk
# fstype: "NAME FSTYPE" lines, what lsblk knows (from udev)
# blkid:  "NAME TYPE" lines, what blkid -p finds
# lv:     "PATH active|off MISSING" lines, MISSING disks in its group
# trim:   disks with TRIM
# pv:     "DEV UUID NAME" lines, vg: "UUID:NAME:SIZE:FREE:MISSING:EXPORTED"
# isluks: devices with LUKS that blkid doesn't report
# sum:    the checksum of /proc/partitions
# mdstat: /proc/mdstat, absent without the md driver
reset()
{
  local f
  for f in calls tree fstype blkid lv trim pv vg isluks; do : > "$T/$f"; done
  echo 1 > "$T/sum"
  rm -f "$T/mdstat"
  unset DEVICES PROC_PARTITIONS_MD5
  PARTITIONS=()
  RAIDARRAYS=()
}

called() { local IFS=' '; echo "$*" >> "$T/calls"; }
count() { grep -c "^$1" "$T/calls"; }

node_of()
{ # /dev/VG/LV as the name of its node
  local vg lv
  if [ -L "$1" ]; then set -- "$(command readlink "$1")"; fi
  case $1 in
    /dev/mapper/*) echo "$1" ;;
    # the Nth device-mapper node of the tree
    /dev/dm-*) awk -v n="${1#/dev/dm-}" '$2 ~ "^/dev/mapper/" && !seen[$2]++ && dm++ == n { print $2 }' "$T/tree" ;;
    /dev/*/*)
      vg=${1#/dev/} lv=${1##*/}
      vg=${vg%/*}
      echo "/dev/mapper/${vg//-/--}-${lv//-/--}" ;;
    *) echo "$1" ;;
  esac
}

walk()
{ # up|down NODE: as lsblk, a device again below each parent
  local p n t
  awk -v n="$2" '$2 == n { print $2, $3; exit }' "$T/tree"
  while IFS=' ' read -r p n t; do
    if [ "$1" = up ]; then
      [ "$p" != "$2" ] || walk up "$n"
    else
      [ "$n" != "$2" ] || [ "$p" = - ] || walk down "$p"
    fi
  done < "$T/tree"
}

lsblk()
{ # -FLAGS COLUMNS [DEV]
  local dir=up dev
  called lsblk "$@"
  if [ "$1 $2" == "-dnbo DISC-MAX" ]; then
    # also of a partition
    if grep -qx "$(echo "$3" | sed -E 's/(n[0-9]+)p[0-9]+$/\1/')" "$T/trim"; then echo "  2199023255040"; else echo "              0"; fi
    return
  fi
  [[ $1 != *s* ]] || dir=down
  if [ -n "$3" ]; then
    dev=$(node_of "$3")
    grep -qF -- " $dev " "$T/tree" || { echo "lsblk: $3: not a block device" >&2; return 32; }
  fi
  for dev in ${dev:-$(awk '$1 == "-" { print $2 }' "$T/tree")}; do
    walk $dir "$dev"
  done | case $2 in
    NAME,TYPE|NAME,TYPE,MOUNTPOINTS) cat ;;
    FSTYPE) awk 'NR == FNR { fs[$1] = $2; next } { print fs[$1] }' "$T/fstype" - ;;
    *) echo "unexpected column $2" >&2 ;;
  esac
}

blkid()
{
  called blkid "$@"
  [ "${*:1:$#-1}" = $'-p\t-s\tTYPE\t-o\tvalue' ] || { echo "unexpected: blkid $*" >&2; return 4; }
  awk -v d="$(node_of "${*: -1}")" '$1 == d { print $2; ok = 1 } END { exit ok ? 0 : 2 }' "$T/blkid"
}

lvs()
{
  called lvs "$@"
  [[ $* == *lv_active=active* ]] || { echo "lvs: inactive volumes are not excluded" >&2; return 5; }
  [[ $* == *vg_missing_pv_count=0* ]] || { echo "lvs: incomplete groups are not excluded" >&2; return 5; }
  echo '  WARNING: a warning of lvs' >&2
  awk '$2 == "active" && $3 == 0 { print "  " $1 }' "$T/lv"
}

pvs() { awk -v d="${*: -1}" -v f=$([[ $* == *vg_name* ]] && echo 3 || echo 2) '$1 == d { print "  " $f }' "$T/pv"; }
vgs()
{
  [[ $* == *-S* ]] || { cat "$T/vg"; return; }
  command grep "^${*: -1}:" <<< "$(sed 's/^/vg_uuid=/' "$T/vg")" | sed 's/^vg_uuid=/  /'
}
cryptsetup() { [ "$1" == isLuks ] && command grep -qxF -- "$2" "$T/isluks"; }

# like the real one it fails on dm and md devices
hdparm()
{
  called hdparm "$@"
  case $2 in
    /dev/sd*) ;;
    *) echo "HDIO_DRIVE_CMD(identify) failed" >&2; return 5 ;;
  esac
  echo "ATA device"
  ! grep -qx "$(echo "$2" | tr -d 0-9)" "$T/trim" || echo "   *  Data Set Management TRIM supported"
}

md5sum() { cat "$T/sum"; }

grep() { command grep "${@/#\/proc\/mdstat/$T/mdstat}"; }

listed()
{ # what was read, on one line
  local IFS=' '
  echo "${DEVICES[*]}"
}

# ------------------------------------------------------------------ sizes
for loc in '' C sv_SE.UTF-8 de_DE.UTF-8; do
  # bash warns about a locale the host doesn't have
  [ -z "$( (export LC_ALL="$loc") 2>&1)" ] || continue
  if [ -n "$loc" ]; then export LC_ALL="$loc"; else unset LC_ALL; fi
  while IFS=' ' read -r bytes size; do
    eq "[$loc] nice_size $bytes" "$size" "$(nice_size "$bytes")"
  done << 'ROWS'
0 0 MB
1048576 1 MB
1572863 1 MB
1572864 2 MB
104857600 100 MB
107374182 102 MB
107374183 0.1 GB
161061273 0.1 GB
161061274 0.2 GB
512000000 0.5 GB
1020054732 0.9 GB
1020054733 1.0 GB
1073741824 1.0 GB
118111600640 110.0 GB
256060514304 238.5 GB
1099511627776 1024.0 GB
36028797018963968 33554432.0 GB
ROWS
done
unset LC_ALL
eq "nice_size without a size" "" "$(nice_size '' 2>&1)"
eq "nice_size without an argument" "" "$(nice_size 2>&1)"

# --------------------------------------------------------- plain and RAID
reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda /dev/sda3 part
/dev/sda3 /dev/md1 raid1
- /dev/sdb disk
/dev/sdb /dev/sdb1 part
/dev/sdb1 /dev/md1 raid1
/dev/sdb /dev/sdb2 part
/dev/sdb2 /dev/md0 linear
- /dev/sdc disk
/dev/sdc /dev/sdc1 part
- /dev/sdd disk
- /dev/sr0 rom
- /dev/sde disk
/dev/sde /dev/sde1 part
- /dev/sdf disk
/dev/sdf /dev/sdf1 part
TREE
printf '%s\n' '/dev/sda1 ext4' '/dev/sda3 linux_raid_member' '/dev/sdb1 linux_raid_member' \
  '/dev/sdb2 linux_raid_member' '/dev/md1 ext4' > "$T/blkid"
# the installer's own stick, and disks of a firmware RAID
printf '%s\n' '/dev/sdc1 iso9660' '/dev/sde isw_raid_member' '/dev/sdf ddf_raid_member' > "$T/fstype"
err=$(block_devices init 2>&1); eq "plain and RAID: no messages" "" "$err"
: > "$T/calls"
block_devices init
eq "plain and RAID" \
  "/dev/sda:disk /dev/sda1:part /dev/sda2:part /dev/sdb:disk /dev/sdd:disk /dev/md0:other /dev/md1:other" \
  "$(listed)"
eq "plain and RAID: no LVM call" 0 "$(count lvs)"

# whole disks in an array with partitions: these are below each disk
reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/md0 raid1
- /dev/sdb disk
/dev/sdb /dev/md0 raid1
/dev/md0 /dev/md0p1 part
TREE
printf '%s\n' '/dev/sda linux_raid_member' '/dev/sdb linux_raid_member' > "$T/blkid"
block_devices init
eq "partitioned array: each once" \
  "/dev/sda:disk /dev/md0p1:part /dev/sdb:disk /dev/md0:other" "$(listed)"

# ----------------------------------------------------------- LVM and LUKS
# sda2: group my-vg on LUKS and on sdb1; sda3: open, empty; sda4: locked;
# sda5: open, holds an array member; sdc: LUKS on the whole disk;
# md0: LUKS on it, md1: a disk of group data, md2: empty
reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda2 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/my--vg-my--lv lvm
/dev/sda /dev/sda3 part
/dev/sda3 /dev/mapper/crypt1 crypt
/dev/sda /dev/sda4 part
/dev/sda /dev/sda5 part
/dev/sda5 /dev/mapper/crypt5 crypt
- /dev/sdb disk
/dev/sdb /dev/sdb1 part
/dev/sdb1 /dev/mapper/my--vg-my--lv lvm
/dev/sdb1 /dev/mapper/my--vg-luks lvm
/dev/mapper/my--vg-luks /dev/mapper/crypt2 crypt
/dev/sdb1 /dev/mapper/my--vg-pv lvm
/dev/sdb1 /dev/mapper/my--vg-pool_tmeta lvm
- /dev/sdc disk
/dev/sdc /dev/mapper/crypt3 crypt
- /dev/sdd disk
/dev/sdd /dev/sdd1 part
/dev/sdd1 /dev/md0 raid1
/dev/md0 /dev/mapper/crypt4 crypt
/dev/sdd /dev/sdd2 part
/dev/sdd2 /dev/md1 raid1
/dev/md1 /dev/mapper/data-d_1 lvm
/dev/sdd /dev/sdd3 part
/dev/sdd3 /dev/md2 raid1
/dev/sdd /dev/sdd4 part
/dev/sdd4 /dev/mapper/half-first lvm
TREE
cat > "$T/blkid" << 'BLKID'
/dev/sda1 ext4
/dev/sda2 crypto_LUKS
/dev/mapper/crypt0 LVM2_member
/dev/mapper/my--vg-my--lv ext4
/dev/sda3 crypto_LUKS
/dev/sda4 crypto_LUKS
/dev/sda5 crypto_LUKS
/dev/mapper/crypt5 linux_raid_member
/dev/sdb1 LVM2_member
/dev/mapper/my--vg-luks crypto_LUKS
/dev/mapper/my--vg-pv LVM2_member
/dev/sdc crypto_LUKS
/dev/sdd1 linux_raid_member
/dev/md0 crypto_LUKS
/dev/sdd2 linux_raid_member
/dev/md1 LVM2_member
/dev/sdd3 linux_raid_member
/dev/sdd4 LVM2_member
BLKID
# half: a disk is missing, first is active all the same; old: inactive
cat > "$T/lv" << 'LV'
/dev/my-vg/my-lv active 0
/dev/my-vg/luks active 0
/dev/my-vg/pv active 0
/dev/data/d_1 active 0
/dev/half/first active 1
/dev/old/root off 0
LV
block_devices init
eq "LVM and LUKS: disks" $'/dev/sda\n/dev/sdb\n/dev/sdc\n/dev/sdd' "$(block_devices listall disk)"
eq "LVM and LUKS: partitions" /dev/sda1 "$(block_devices listall part)"
eq "LVM and LUKS: others" \
  $'/dev/data/d_1\n/dev/mapper/crypt1\n/dev/mapper/crypt2\n/dev/mapper/crypt3\n/dev/mapper/crypt4\n/dev/md2\n/dev/my-vg/my-lv' \
  "$(block_devices listall other | LC_ALL=C sort)"
eq "LVM and LUKS: one LVM call" 1 "$(count lvs)"
err=$(block_devices rescan 2>&1); eq "LVM and LUKS: no messages" "" "$err"
echo 'an earlier line' > "$T/log"
LOG=$T/log
err=$(block_devices rescan 2>&1); eq "LVM and LUKS: no messages with a log" "" "$err"
unset LOG
eq "LVM and LUKS: messages of lvs are logged" \
  $'an earlier line\n  WARNING: a warning of lvs' "$(cat "$T/log")"

# --------------------------------------------------------- init and rescan
reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda /dev/sda11 part
TREE
block_devices init
block_devices use /dev/sda1
before=$(listed)
# new content, the same /proc/partitions
echo '/dev/sda2 LVM2_member' > "$T/blkid"
: > "$T/calls"
block_devices init
eq "init: nothing changed" "$before" "$(listed)"
eq "init: nothing read" "" "$(cat "$T/calls")"
PARTITIONS=( "/dev/sda1:/:ext4:defaults:1::-F:yes" "/dev/gone:/home:ext4:defaults:2:-c -v:-F:yes" )
block_devices rescan
want="/dev/sda:disk /dev/sda1:part:used /dev/sda11:part"
eq "rescan" "$want" "$(listed)"
eq "rescan: unused" /dev/sda11 "$(block_devices list part)"
block_devices init
eq "init after a rescan" "$want" "$(listed)"
PARTITIONS=()
block_devices rescan
eq "rescan: unassigned" "/dev/sda:disk /dev/sda1:part /dev/sda11:part" "$(listed)"
: > "$T/blkid"
echo 2 > "$T/sum"
block_devices init
eq "init: /proc/partitions changed" \
  "/dev/sda:disk /dev/sda1:part /dev/sda2:part /dev/sda11:part" "$(listed)"

reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/sda /dev/sda2 part
/dev/sda2 /dev/mapper/my--vg-my--lv lvm
TREE
printf '/dev/sda1 crypto_LUKS\n/dev/sda2 LVM2_member\n' > "$T/blkid"
echo '/dev/my-vg/my-lv active 0' > "$T/lv"
PARTITIONS=( "/dev/my-vg/my-lv:/:ext4:defaults:1::-F:yes" "/dev/mapper/crypt0:/home:ext4:defaults:2::-F:yes" )
block_devices rescan
eq "rescan: volume and LUKS in use" "" "$(block_devices list other)"
eq "rescan: volume and LUKS listed" $'/dev/mapper/crypt0\n/dev/my-vg/my-lv' \
  "$(block_devices listall other | LC_ALL=C sort)"

# ------------------------------------------------- rescan and the RAID step
# md0: a partition, a whole disk and a spare; md1: no members yet
reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda /dev/sda11 part
- /dev/sdb disk
- /dev/sdc disk
TREE
block_devices init
RAIDARRAYS=( "md0:1:/dev/sda1,/dev/sdb:/dev/sda2" "md1:5::" )
want="/dev/sda:disk /dev/sda1:part:used /dev/sda2:part:used /dev/sda11:part /dev/sdb:disk:used /dev/sdc:disk"
pending="$want /dev/md0:other:used /dev/md1:other:used"
err=$(block_devices rescan 2>&1); eq "pending array: no messages without mdstat" "" "$err"
block_devices rescan
eq "pending array: no mdstat" "$pending" "$(listed)"
# md10 is not md1
printf 'Personalities : [raid1]\nmd10 : active raid1 sdx[1] sdy[0]\nunused devices: <none>\n' > "$T/mdstat"
block_devices rescan
block_devices rescan
eq "pending array: listed once" "$pending" "$(listed)"
# what raid_setup does when a member is removed, and after the start
RAIDARRAYS[0]="md0:1:/dev/sda1,/dev/sdb:"
block_devices free /dev/sda2
eq "pending array: removed member" $'/dev/sda2\n/dev/sda11' "$(block_devices list part)"
block_devices rescan
eq "pending array: removed member after a rescan" $'/dev/sda2\n/dev/sda11' "$(block_devices list part)"
block_devices free /dev/md0
eq "pending array: free after the start" /dev/md0 "$(block_devices list other)"

# md0 is started, md1 still isn't
printf '%s\n' '/dev/sda1 /dev/md0 raid1' '/dev/sdb /dev/md0 raid1' >> "$T/tree"
printf '%s\n' '/dev/sda1 linux_raid_member' '/dev/sdb linux_raid_member' > "$T/blkid"
printf 'Personalities : [raid1]\nmd0 : active raid1 sdb[1] sda1[0]\nunused devices: <none>\n' > "$T/mdstat"
want="/dev/sda:disk /dev/sda2:part /dev/sda11:part /dev/sdb:disk:used /dev/sdc:disk"
block_devices rescan
eq "started array" "$want /dev/md0:other /dev/md1:other:used" "$(listed)"
PARTITIONS=( "/dev/md0:/:ext4:defaults:1::-F:yes" )
block_devices rescan
eq "started array, assigned" "$want /dev/md0:other:used /dev/md1:other:used" "$(listed)"
PARTITIONS=()
for type in crypto_LUKS LVM2_member; do
  echo "/dev/md0 $type" >> "$T/blkid"
  block_devices rescan
  eq "started array, $type on it" "$want /dev/md1:other:used" "$(listed)"
  sed '$d' "$T/blkid" > "$T/blkid.new" && mv "$T/blkid.new" "$T/blkid"
done

# ---------------------------------------------------------- mount options
reset
cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/lunar-root lvm
/dev/mapper/crypt0 /dev/mapper/lunar-home lvm
/dev/sda /dev/sda2 part
/dev/sda2 /dev/md0 raid1
- /dev/sdb disk
/dev/sdb /dev/sdb1 part
/dev/sdb1 /dev/mapper/lunar-home lvm
/dev/sdb /dev/sdb2 part
/dev/sdb2 /dev/md0 raid1
/dev/md0 /dev/mapper/crypt1 crypt
TREE
TRIM='defaults,noatime,discard'
while IFS=' ' read -r trim dev fs want; do
  echo "$trim" | tr , '\n' > "$T/trim"
  eq "TRIM on $trim: $dev, $fs" "$want" "$(determine_mount_opts "$dev" "$fs" 2> /dev/null)"
done << ROWS
/dev/sda /dev/lunar/root ext4 $TRIM
/dev/sda /dev/lunar/root vfat defaults,noatime
/dev/sda /dev/lunar/root swap defaults,discard
/dev/sda /dev/mapper/crypt0 btrfs $TRIM
none /dev/lunar/root ext4 defaults
/dev/sdb /dev/lunar/root ext4 defaults
/dev/sda /dev/lunar/home ext4 defaults
/dev/sdb /dev/lunar/home ext4 defaults
/dev/sda,/dev/sdb /dev/lunar/home ext4 $TRIM
/dev/sda,/dev/sdb /dev/mapper/crypt1 xfs $TRIM
/dev/sda /dev/mapper/crypt1 xfs defaults
/dev/sda,/dev/sdb /dev/md0 ext4 defaults
/dev/sda /dev/sda1 ext4 $TRIM
/dev/sda /dev/sda ext4 $TRIM
/dev/sdb /dev/sda1 ext4 defaults
/dev/sda /dev/sda9 ext4 $TRIM
ROWS
: > "$T/calls"
determine_mount_opts /dev/sda1 ext4 > /dev/null
eq "a partition itself is asked" 'hdparm -I /dev/sda1' "$(grep hdparm "$T/calls")"

# NVMe: hdparm can't ask it, so the kernel is. nvme0n1: p1 plain, p2 LUKS with
# LVM, p3 half of a volume group with sda1, p4 half of one with nvme1n1, p5
# RAID. sda has a partition of its own.
cat > "$T/tree" << 'TREE'
- /dev/nvme0n1 disk
/dev/nvme0n1 /dev/nvme0n1p1 part
/dev/nvme0n1 /dev/nvme0n1p2 part
/dev/nvme0n1p2 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/lunar-root lvm
/dev/nvme0n1 /dev/nvme0n1p3 part
/dev/nvme0n1p3 /dev/mapper/mix-sata lvm
/dev/nvme0n1 /dev/nvme0n1p4 part
/dev/nvme0n1p4 /dev/mapper/mix-nvme lvm
/dev/nvme0n1 /dev/nvme0n1p5 part
/dev/nvme0n1p5 /dev/md0 raid1
/dev/md0 /dev/mapper/crypt1 crypt
- /dev/nvme1n1 disk
/dev/nvme1n1 /dev/mapper/mix-nvme lvm
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/mix-sata lvm
/dev/sda /dev/sda2 part
- /dev/vda disk
TREE
while IFS=' ' read -r trim dev fs want; do
  echo "$trim" | tr , '\n' > "$T/trim"
  : > "$T/calls"
  eq "NVMe, TRIM on $trim: $dev, $fs" "$want" "$(determine_mount_opts "$dev" "$fs" 2> /dev/null)"
  eq "NVMe, TRIM on $trim: $dev, hdparm" "" "$(grep 'hdparm.*nvme' "$T/calls")"
  eq "NVMe, TRIM on $trim: $dev, lsblk" "" "$(grep 'DISC-MAX.*/dev/[^n]' "$T/calls")"
done << ROWS
/dev/nvme0n1 /dev/nvme0n1p1 ext4 $TRIM
/dev/nvme0n1 /dev/nvme0n1p1 vfat defaults,noatime
/dev/nvme0n1 /dev/nvme0n1p1 swap defaults,discard
/dev/nvme0n1 /dev/nvme0n1 ext4 $TRIM
none /dev/nvme0n1p1 ext4 defaults
none /dev/nvme0n1p1 swap defaults
/dev/nvme1n1 /dev/nvme0n1p1 ext4 defaults
/dev/nvme0n1 /dev/nvme0n1p9 ext4 $TRIM
/dev/nvme0n1 /dev/mapper/crypt0 btrfs $TRIM
/dev/nvme0n1 /dev/lunar/root ext4 $TRIM
/dev/nvme0n1 /dev/lunar/root swap defaults,discard
none /dev/lunar/root ext4 defaults
/dev/nvme0n1,/dev/sda /dev/mix/sata xfs $TRIM
/dev/nvme0n1 /dev/mix/sata xfs defaults
/dev/sda /dev/mix/sata xfs defaults
/dev/nvme0n1,/dev/nvme1n1 /dev/mix/nvme ext4 $TRIM
/dev/nvme0n1 /dev/mix/nvme ext4 defaults
/dev/nvme1n1 /dev/mix/nvme ext4 defaults
/dev/nvme0n1 /dev/md0 ext4 defaults
/dev/nvme0n1 /dev/mapper/crypt1 ext4 $TRIM
/dev/sda /dev/sda2 ext4 $TRIM
/dev/nvme0n1 /dev/sda2 ext4 defaults
/dev/vda /dev/vda ext4 defaults
ROWS

# LUKS on something that is no disk
printf '%s\n' '- /dev/loop0 loop' '/dev/loop0 /dev/mapper/crypt0 crypt' > "$T/tree"
eq "no disk below" defaults "$(determine_mount_opts /dev/mapper/crypt0 ext4 2> /dev/null)"

# -------------------------------------------------- devices typed by hand
# answers: one per line, for menus and input boxes; "-" is Cancel
# blocks:  block devices that lsblk doesn't know
dlg()
{
  local kind='' text ans
  while [ -z "$kind" ]; do
    case $1 in
      --msgbox|--yesno|--inputbox|--menu) kind=${1#--} ;;
      --title|--ok-label|--cancel-label|--default-item) shift ;;
    esac
    shift
  done
  text=$1
  [ "$kind" != msgbox ] || { echo "$text" >> "$T/shown"; return 0; }
  # Cancel, so that no menu asks for ever
  if ! builtin [ -s "$T/answers" ]; then
    echo "no answer for $kind: $text" >> "$T/unanswered"
    return 1
  fi
  ans=$(head -n 1 "$T/answers")
  sed 1d "$T/answers" > "$T/rest"
  mv "$T/rest" "$T/answers"
  [ "$ans" != - ] || return 1
  echo "$ans"
}
DIALOG=$'dlg\n--stdout'
LOG=$T/log
CONFIRM=off
answer() { printf '%s\n' "$@" > "$T/answers"; : > "$T/shown"; }
readlink() { [ $# -gt 1 ] || return 1; node_of "$2"; }
function [
{
  local not=
  # the model's devices exist, whatever is in /dev of this machine
  if builtin [ "$1" == -e ] && [[ $2 == /dev/* ]]; then set -- -b "${@:2}"; fi
  if builtin [ "$1" == '!' ] && builtin [ "$2" == -b ]; then not=1; shift; fi
  # as the real one: "[ -b ]" is true
  if builtin [ "$1" == -b ] && builtin [ "$2" != ']' ]; then
    if builtin [ -n "$2" ] && command grep -qE -- "(^| )$(node_of "$2")( |\$)" "$T/tree" "$T/blocks"; then
      builtin [ -z "$not" ]
    else
      builtin [ -n "$not" ]
    fi
  else
    builtin [ ${not:+'!'} "$@"
  fi
}

typed_model()
{
  reset
  cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda1 /dev/mapper/crypt0 crypt
/dev/sda /dev/sda2 part
/dev/sda2 /dev/mapper/my--vg-my--lv lvm
/dev/sda /dev/sda3 part
/dev/sda /dev/sda4 part
/dev/sda4 /dev/md0 raid1
TREE
  printf '%s\n' '/dev/sda1 crypto_LUKS' '/dev/sda2 LVM2_member' '/dev/sda4 linux_raid_member' > "$T/blkid"
  echo '/dev/my-vg/my-lv active 0' > "$T/lv"
  echo /dev/odd > "$T/blocks"
  unset ROOT BOOT
  block_devices rescan
}
ln -s /dev/mapper/crypt0 "$T/link-crypt"
ln -s /dev/mapper/my--vg-my--lv "$T/link-lv"
ln -s /dev/sda3 "$T/link-part"
menu_list_targets() { :; }
NAMES="/dev/sda3 /dev/sda3
$T/link-part /dev/sda3
/dev/dm-0 /dev/mapper/crypt0
/dev/mapper/crypt0 /dev/mapper/crypt0
$T/link-crypt /dev/mapper/crypt0
/dev/dm-1 /dev/my-vg/my-lv
/dev/mapper/my--vg-my--lv /dev/my-vg/my-lv
/dev/my-vg/my-lv /dev/my-vg/my-lv
$T/link-lv /dev/my-vg/my-lv
/dev/md0 /dev/md0
/dev/sda2 /dev/sda2
/dev/odd /dev/odd"
while IFS=' ' read -r NAME WANT; do
  for MENU in menu_get_partition menu_select_device; do
    # step W refuses it, see below
    [ "$MENU $NAME" != "menu_select_device /dev/sda2" ] || continue
    typed_model
    answer New "$NAME"
    $MENU > "$T/result"
    eq "$MENU, $NAME" "$WANT" "$(cat "$T/result")"
    eq "$MENU, $NAME: no message" "" "$(cat "$T/shown")"
  done
done <<< "$NAMES"
for MENU in menu_get_partition menu_select_device; do
  for NAME in '' -; do
    typed_model
    answer New "$NAME"
    eq "$MENU, nothing typed <$NAME>" "" "$($MENU 2>&1)"
    eq "$MENU, nothing typed <$NAME>: no message" "" "$(cat "$T/shown")"
  done
  for NAME in /dev/ /dev/none '/dev/sda3 x'; do
    answer New "$NAME"
    eq "$MENU, <$NAME>" "" "$($MENU 2>&1)"
    eq "$MENU, <$NAME>: message" "Device $NAME does not exist or is not a valid device node. Perhaps you need to load a kernel module or start a subsystem first?" "$(cat "$T/shown")"
  done
done

# step M: assigned under the usual name, and unassigned when typed again
while IFS=' ' read -r NAME WANT; do
  typed_model
  answer New "$NAME" ext4 /srv -
  menu_select_partitions
  eq "step M, $NAME: assigned" "$WANT:/srv:ext4" "$(cut -d: -f1-3 <<< "${PARTITIONS[*]}")"
  answer New "$NAME" -
  menu_select_partitions
  eq "step M, $NAME again: unassigned" 0 ${#PARTITIONS[@]}
  eq "step M, $NAME again: message" "Unassigned partition $WANT. You can now change the parameters for this partition if you wish." "$(cat "$T/shown")"
done <<< "$NAMES"

# step W: what is used isn't offered, so it can't be typed either
while IFS=' ' read -r NAME WANT; do
  for USE in assigned member spare; do
    typed_model
    case $USE in
      assigned) PARTITIONS=( "$WANT:/srv:ext4:defaults:2::-F:yes" ) ;;
      member) RAIDARRAYS=( "md1:1:/dev/sdx,$WANT:" ) ;;
      spare)  RAIDARRAYS=( "md1:1:/dev/sdx:$WANT" ) ;;
    esac
    block_devices rescan
    answer New "$NAME"
    eq "step W, $NAME, $USE" "" "$(menu_select_device)"
    eq "step W, $NAME, $USE: message" "Device $WANT is already in use!" "$(cat "$T/shown")"
  done
done <<< "$NAMES"

# ------------------------------------------------- RAID that isn't started
# sdb: LUKS on the whole disk; sdc1: old RAID metadata, sdc2: nothing blkid
# reports, sdc3: empty; sdd: LVM on a partition; sde: empty
raid_model()
{
  typed_model
  cat >> "$T/tree" << 'TREE'
- /dev/sdb disk
- /dev/sdc disk
/dev/sdc /dev/sdc1 part
/dev/sdc /dev/sdc2 part
/dev/sdc /dev/sdc3 part
- /dev/sdd disk
/dev/sdd /dev/sdd1 part
- /dev/sde disk
TREE
  printf '%s\n' '/dev/sdb crypto_LUKS' '/dev/sdc1 linux_raid_member' '/dev/sdd1 LVM2_member' >> "$T/blkid"
  echo '/dev/sda2 u1 my-vg' > "$T/pv"
  echo 'u1:my-vg:0:0:0:' > "$T/vg"
  RAIDARRAYS=( "md1:1::" )
  echo 'md0 : active raid1 sda4[0]' > "$T/mdstat"
  block_devices rescan
}
offered() { menu_list_devices | grep ^/dev/ | tr '\n' ' '; }
GROUP_TEXT() { echo "/dev/sda2 is a disk of volume group ${2:-my-vg}, which step G can't delete. Erasing it can destroy all volumes of the group, also on other disks. To erase it all the same, use a shell ($1wipefs -a /dev/sda2)."; }
SHELL_TEXT() { echo "$1 holds LVM data. Erase it in a shell first (wipefs -a $1)."; }
Y_TEXT() { echo "$1 is encrypted (LUKS). Erase it in step Y first: unlock it, or encrypt it again if you don't have the passphrase, then choose Erase."; }

raid_model
eq "step W, offered" "/dev/sda3 /dev/sdc2 /dev/sdc3 /dev/sda /dev/sdb /dev/sdc /dev/sdd /dev/sde /dev/mapper/crypt0 /dev/md0 /dev/my-vg/my-lv " "$(offered)"
PARTITIONS=( /dev/sdc3:/srv:ext4:defaults:2::-F:yes )
block_devices rescan
eq "step W, offered without the disk of a selected partition" "/dev/sda3 /dev/sdc2 /dev/sda /dev/sdb /dev/sdd /dev/sde /dev/mapper/crypt0 /dev/md0 /dev/my-vg/my-lv " "$(offered)"
answer New /dev/sdc
eq "step W, the disk of a selected partition" "" "$(menu_select_device)"
eq "step W, the disk of a selected partition: message" "Device /dev/sdc is already in use!" "$(cat "$T/shown")"
# the other way round
PARTITIONS=( /dev/sdc:/srv:ext4:defaults:2::-F:yes )
eq "step W, offered without partitions of a selected disk" "/dev/sda3 " "$(offered | grep -o '/dev/sd[ac][0-9] ')"
PARTITIONS=()
RAIDARRAYS=( "md1:1:/dev/sdc2:/dev/sde" )
block_devices rescan
eq "step W, offered without the disk of a member" "/dev/sda /dev/sdb /dev/sdd " "$(offered | grep -o '/dev/sd[a-e] ' | tr -d '\n')"

while IFS='|' read -r NAME ANSWERS WANT TEXT; do
  raid_model
  echo /dev/sdc2 > "$T/isluks"
  case $NAME in
    incomplete) echo 'u1:my-vg:0:0:1:' > "$T/vg" ;;
    exported)   echo 'u1:my-vg:0:0:0:exported' > "$T/vg" ;;
    "two with one name") printf '%s\n' 'u1:my-vg:0:0:1:' 'u2:my-vg:0:0:0:' > "$T/vg" ;;
    "odd name") echo 'u1:my$vg:0:0:1:' > "$T/vg" ;;
  esac
  answer ${ANSWERS//,/$'\t'}
  eq "step W, $NAME" "$WANT" "$(menu_select_device)"
  eq "step W, $NAME: message" "$TEXT" "$(cat "$T/shown")"
done << ROWS
locked or open LUKS|New,/dev/sda1||$(Y_TEXT /dev/sda1)
LUKS that blkid doesn't report|New,/dev/sdc2||$(Y_TEXT /dev/sdc2)
LUKS from the list|/dev/sdc2||$(Y_TEXT /dev/sdc2)
LVM|New,/dev/sda2||/dev/sda2 is a disk of volume group my-vg. Delete the group in step G first, which erases all its volumes.
incomplete|New,/dev/sda2||$(GROUP_TEXT 'vgchange -an my-vg, then ')
exported|New,/dev/sda2||$(GROUP_TEXT '')
two with one name|New,/dev/sda2||$(GROUP_TEXT 'vgchange -an -S vg_uuid=u1, then ')
odd name|New,/dev/sda2||$(GROUP_TEXT 'vgchange -an -S vg_uuid=u1, then ' 'my$vg')
LVM without a group|New,/dev/sdd1||$(SHELL_TEXT /dev/sdd1)
a disk with LVM on it|/dev/sdd||/dev/sdd can't be used: $(SHELL_TEXT /dev/sdd1)
LUKS on a disk|/dev/sdb||/dev/sdb is encrypted (LUKS). Erase it in a shell first (wipefs -a /dev/sdb).
old RAID metadata|New,/dev/sdc1|/dev/sdc1|
an empty disk|/dev/sde|/dev/sde|
ROWS

# start: step Y hides a member, so it has to leave the array before
while IFS='|' read -r NAME TEXT; do
  raid_model
  # also LUKS on a volume
  printf '%s\n' '/dev/sdc2 crypto_LUKS' '/dev/mapper/my--vg-my--lv crypto_LUKS' >> "$T/blkid"
  RAIDARRAYS=( "md1:1:$NAME:" )
  eq "start, $NAME" "$TEXT" "$(raid_member_problem "$NAME")"
done << ROWS
/dev/sdc2|/dev/sdc2 is encrypted (LUKS). Remove /dev/sdc2 from the array first. Then erase /dev/sdc2 in step Y: unlock it, or encrypt it again if you don't have the passphrase, then choose Erase.
/dev/sdc|/dev/sdc can't be used: /dev/sdc2 is encrypted (LUKS). Remove /dev/sdc from the array first. Then erase /dev/sdc2 in step Y: unlock it, or encrypt it again if you don't have the passphrase, then choose Erase.
/dev/sdb|/dev/sdb is encrypted (LUKS). Remove /dev/sdb from the array first. Then erase /dev/sdb in a shell (wipefs -a /dev/sdb).
/dev/sda2|/dev/sda2 is a disk of volume group my-vg. Delete the group in step G first, which erases all its volumes.
/dev/sdc1|
ROWS

# step M: a member or spare, what is on one and what one is on
while IFS='|' read -r RECORD NAME WANT; do
  raid_model
  RAIDARRAYS=( md0:1:/dev/sda4: "$RECORD" )
  block_devices rescan
  answer New "$NAME" -
  menu_select_partitions
  eq "step M, $NAME, $RECORD" "$WANT is used by RAID array md1. Remove it there first." "$(cat "$T/shown")"
  eq "step M, $NAME, $RECORD: not selected" 0 ${#PARTITIONS[@]}
done << ROWS
md1:1:/dev/sda3:|/dev/sda3|/dev/sda3
md1:1:/dev/sda3:|$T/link-part|/dev/sda3
md1:1:/dev/sde:/dev/sda3|/dev/sda3|/dev/sda3
md1:1:/dev/mapper/crypt0:|/dev/dm-0|/dev/mapper/crypt0
md1:1:/dev/my-vg/my-lv:|$T/link-lv|/dev/my-vg/my-lv
md1:1:/dev/sdc:|/dev/sdc3|/dev/sdc3
md1:1:/dev/sdc3:|/dev/sdc|/dev/sdc
ROWS
# no member any more; an array that is started; a name that only starts alike
for RECORD in md1:1:: md0:1:/dev/sda3: md1:1:/dev/sda33:; do
  raid_model
  RAIDARRAYS=( "$RECORD" )
  answer New /dev/sda3 ext4 /srv -
  menu_select_partitions
  eq "step M, $RECORD" "/dev/sda3:/srv" "$(cut -d: -f1,2 <<< "${PARTITIONS[*]}")"
done
# selected all the same: it can be unassigned
RAIDARRAYS=( md1:1:/dev/sda3: )
answer /dev/sda3 -
menu_select_partitions
eq "step M, a selected member" 0 ${#PARTITIONS[@]}

eq "questions without an answer" "" "$(cat "$T/unanswered" 2> /dev/null)"

[ $FAILED = 0 ] && echo "PASS"
exit $FAILED
