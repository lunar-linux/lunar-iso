#!/usr/bin/env bash
# Unit tests of the LVM screen (lunar-install/lib/lvm.lunar): bash tests/unit/lvm.sh
# No root and no devices: the storage commands are functions that log their
# arguments to $T/calls and read a model in $T. The dialog takes its answers
# from $T/answers and logs what it showed to $T/shown.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
unset LC_ALL
FAILED=0
LOG=$T/log
DIALOG="dlg
--stdout"
GB=1073741824

for lib in dialogs storage discs filesystems luks lvm partitions; do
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
# vg:     "UUID:NAME:SIZE:FREE:MISSING:EXPORTED" lines
# lv:     "GROUP_UUID UUID:NAME:SIZE:ACTIVE:PATH" lines
# on:     "UUID POOL_UUID:ORIGIN_UUID" lines, what a volume in lv depends on
# pv:     "GROUP_UUID DEV:SIZE" lines
# free:   "DEV KIND" lines, unused devices of the installer's list
# size:   "DEV BYTES" lines, 1 GB for others
# blkid:  "DEV TYPE" lines
# stack:  "DEV NAME TYPE" lines, what is below DEV, itself first
# users:  "DEV NAME TYPE" lines, what is on DEV, itself last
# wipefs: "DEV TYPE" lines, the signatures wipefs lists
# fail:   a command line starting with this text fails
# broken: reading commands (vgs, lvs, pvs) that fail
# keep:   when it exists, removing does nothing and still succeeds
reset()
{
  local f
  for f in calls vg lv on pv free size blkid wipefs stack users fail broken answers shown log; do : > "$T/$f"; done
  rm -f "$T/keep" "$T/then-broken"
  PARTITIONS=()
  CONFIRM=on
}

called()
{
  local IFS=' ' line
  # nothing may be asked on the terminal
  if read -r line; then echo "$1 could read from stdin" >> "$T/calls"; fi
  echo "$*" >> "$T/calls"
  if [ -s "$T/fail" ] && [[ "$*" == "$(cat "$T/fail")"* ]]; then
    seq 1 9 | sed "s/^/$1 error /" >&2
    return 5
  fi
}

calls() { cat "$T/calls"; }

# DEV and the rest of its lines in a file of the model
of() { awk -v d="$2" '$1 == d { sub(/^[^ ]+ /, ""); print; ok = 1 } END { exit !ok }' "$T/$1"; }

selected()
{ # FIELD ARGUMENTS...
  local sel=${*: -1}
  [[ $sel == "$1"=?* ]] || { echo "no $1 in: $*" >> "$T/calls"; return 1; }
  echo "${sel#*=}"
}

works()
{ # COMMAND
  ! grep -qx "$1" "$T/broken" || { echo "$1 error" >&2; return 5; }
}
exported() { grep -q "^$1:.*:exported$" "$T/vg"; }
drop() { sed "/$2/d" "$T/$1" > "$T/new"; mv "$T/new" "$T/$1"; }

# As LVM does: success for a UUID that matches nothing, and lvs lists nothing
# of an exported group.
vgs()
{
  local id=''
  works vgs || return
  if [[ $* == *-S* ]]; then id=$(selected vg_uuid "$@") || return 5; fi
  grep "^$id" "$T/vg" | sed 's/^/  /'
  return 0
}
lvs()
{
  local id='' group record
  works lvs || return
  if [[ $* == *-S* ]]; then id=$(selected vg_uuid "$@") || return 5; fi
  while IFS=' ' read -r group record; do
    if exported "$group" || [ "${id:-$group}" != "$group" ]; then continue; fi
    case $* in
      *'-o'?lv_name*) echo "  $(cut -d: -f2 <<< "$record")" ;;
      *origin_uuid*) echo "  $(cut -d: -f1,2 <<< "$record"):$(of on "${record%%:*}" || echo :)" ;;
      *) echo "  $record" ;;
    esac
  done < "$T/lv"
}
pvs()
{
  local id
  works pvs || return
  if [[ $* == *-S* ]]; then
    id=$(selected vg_uuid "$@") || return 5
    of pv "$id" | sed 's/^/  /'
  else
    awk -v d="${*: -1}" '{ split($2, a, ":") } a[1] == d { print "  " $1 }' "$T/pv"
  fi
  return 0
}
for cmd in vgcreate vgextend lvcreate pvremove; do
  eval "$cmd() { called $cmd \"\$@\"; }"
done
vgremove()
{
  local id
  called vgremove "$@" || return
  id=$(selected vg_uuid "$@") || return 5
  if ! exported "$id" && [ ! -e "$T/keep" ]; then drop vg "^$id:"; fi
  # the next lookup fails
  if [ -e "$T/then-broken" ]; then echo vgs > "$T/broken"; fi
}
lvremove()
{
  local id
  called lvremove "$@" || return
  id=$(selected lv_uuid "$@") || return 5
  [ -e "$T/keep" ] || drop lv " $id:"
  if [ -e "$T/then-broken" ]; then echo lvs > "$T/broken"; fi
}
wipefs()
{
  if [ "$1" == -n ]; then of wipefs "${*: -1}"; return 0; fi
  called wipefs "$@"
}
blockdev() { of size "$2" || echo $GB; }
blkid() { of blkid "${*: -1}"; }
stat()
{ # -Lc %Hr:%Lr DEV
  case $3 in
    /dev/lunar/home|/dev/mapper/lunar-home|/dev/dm-1|"$T/by-id") echo 253:1 ;;
    /dev/lunar/root|/dev/dm-0) echo 253:0 ;;
    /dev/dm-9) echo 253:9 ;;
    *) return 1 ;;
  esac
}
# lvm_occupied is tested on real devices: tests/integration/occupied-disks.sh
luks_list_candidates() { :; }
_lsblk=:
is_storage_member() { [[ $(blkid "$1") == *_member ]]; }
storage_stack() { of stack "$1" | tr ' ' '\t' | grep . || printf '%s\tpart\n' "$1"; }
storage_users() { of users "$1" || echo "$1 part"; }
block_devices()
{
  case $1 in
    list) awk -v k="$2" '$2 == k { print $1 }' "$T/free" ;;
    *) local IFS=' '; echo "block_devices $*" >> "$T/calls" ;;
  esac
}

# answers: one per line, for a checklist separated by commas; "-" is Cancel or
# No, "=" the prefilled text. Without an answer: Cancel or No.
answer() { printf '%s\n' "$@" > "$T/answers"; }
shown() { cat "$T/shown"; }

dlg()
{
  local kind='' title='' flags='' text ans IFS=$'\t\n'
  while [ -z "$kind" ]; do
    case $1 in
      --msgbox|--yesno|--inputbox|--menu|--checklist) kind=${1#--} ;;
      --title) title=$2; shift ;;
      --cancel-label) flags+=" [$2]"; shift ;;
      --defaultno) flags+=" defaultno" ;;
    esac
    shift
  done
  text=$1
  shift 3
  echo "$kind$flags: $title$text" >> "$T/shown"
  case $kind in
    msgbox) return 0 ;;
    menu) shift; while [ $# -gt 0 ]; do echo "  $1|$2"; shift 2; done >> "$T/shown" ;;
    checklist) shift; while [ $# -gt 0 ]; do echo "  $1|$2|$3"; shift 3; done >> "$T/shown" ;;
    inputbox) echo "  $1" >> "$T/shown" ;;
  esac
  [ -s "$T/answers" ] || return 1
  ans=$(head -n 1 "$T/answers")
  sed 1d "$T/answers" > "$T/rest"
  mv "$T/rest" "$T/answers"
  case $kind,$ans in
    inputbox,=) echo "$1" ;;
    yesno,yes) return 0 ;;
    yesno,*|*,-) return 1 ;;
    checklist,*) tr ',' '\n' <<< "$ans" ;;
    *) echo "$ans" ;;
  esac
}

# a group lunar with two volumes on one partition, and a free partition
lunar()
{
  reset
  echo "u1:lunar:$((10 * GB)):$((5 * GB + GB / 2)):0" > "$T/vg"
  printf 'u1 l1:root:%s:active:/dev/lunar/root\nu1 l2:home:%s:active:/dev/lunar/home\n' \
    $((3 * GB)) $((GB * 3 / 2)) > "$T/lv"
  echo "u1 /dev/sda1:$((10 * GB))" > "$T/pv"
  echo '/dev/sda2 part' > "$T/free"
}

# ------------------------------------------------------------------- order
lunar
printf 'u2:data:%s:0:0\nu3:Zoo-1.x:%s:%s:1\n' $GB $GB $GB >> "$T/vg"
printf 'u1 l3:Home:%s:active:/dev/lunar/Home\n' $GB >> "$T/lv"
printf 'u1 /dev/sda10:%s\nu1 /dev/sda9:%s\n' $GB $GB >> "$T/pv"
answer lunar -
lvm_setup; eq "status on Done" 0 $?
eq "order in both menus" "menu [Done]: LVM volume groups
  Zoo-1.x|incomplete, a disk is missing
  data|1.0 GB, 0 MB free
  lunar|10.0 GB, 5.5 GB free
  New group|Create a volume group
menu [Back]: Volume group \"lunar\" (10.0 GB, 5.5 GB free)
  Home|1.0 GB, logical volume
  home|1.5 GB, logical volume
  root|3.0 GB, logical volume
  /dev/sda1|10.0 GB, disk in this group
  /dev/sda9|1.0 GB, disk in this group
  /dev/sda10|1.0 GB, disk in this group
  New volume|Create a logical volume
  Add disk|Add a partition, RAID array or encrypted device
  Delete group|Delete the group and its volumes" "$(awk '/LVM volume groups/ && n++ { exit } 1' "$T/shown")"
eq "looking changes nothing" "" "$(calls)"

# two groups with one name
lunar
echo "u2:lunar:$GB:0:0" >> "$T/vg"
echo "u2 l9:home:$GB::/dev/lunar/home" >> "$T/lv"
echo "u2 /dev/sdb1:$GB" >> "$T/pv"
PARTITIONS=( /dev/lunar/home:/home:ext4:defaults:2::-F:yes )
answer 'lunar (/dev/sdb1)' home yes
lvm_setup
eq "same name: tags" $'  lunar (/dev/sda1)|10.0 GB, 5.5 GB free\n  lunar (/dev/sdb1)|1.0 GB, 0 MB free' \
  "$(grep '^  lunar' "$T/shown" | sort -u)"
eq "same name: the right volume" $'lvremove -y -S lv_uuid=l9\nblock_devices rescan' "$(calls)"

# -------------------------------------------------------------- candidates
reset
cat > "$T/free" << 'F'
/dev/sda1 part
/dev/sda2 part
/dev/sda3 part
/dev/sda4 part
/dev/sda5 part
/dev/md0 other
/dev/md1 other
/dev/mapper/crypt0 other
/dev/data/v1 other
/dev/sdc other
/dev/sdb disk
F
printf '/dev/sda2 33554432\n/dev/sda3 33554431\n' > "$T/size"
echo '/dev/sda4 LVM2_member' > "$T/blkid"
cat > "$T/users" << 'U'
/dev/md0 /dev/md0 raid1
/dev/md1 /dev/md1p1 part
/dev/md1 /dev/md1 raid1
/dev/mapper/crypt0 /dev/mapper/crypt0 crypt
/dev/data/v1 /dev/mapper/data-v1 lvm
/dev/sdc /dev/sdc disk
U
PARTITIONS=( /dev/sda5:/:ext4:defaults:1::-F:yes )
eq "candidates" $'/dev/sda1\n/dev/sda2\n/dev/md0\n/dev/mapper/crypt0' "$(lvm_candidates | cut -d: -f1)"

# a whole disk, and something on it, in an array that isn't started
RAIDARRAYS=( md0:1:/dev/sda2: md2:1:/dev/sdd:/dev/sda )
MDSTAT=$T/mdstat
printf '/dev/sda%s\n' '1 /dev/sda1 part' '1 /dev/sda disk' '2 /dev/sda2 part' | tr '\t' ' ' > "$T/stack"
echo 'md0 : active raid1' > "$MDSTAT"
eq "candidates, a disk in a pending array" $'/dev/sda2\n/dev/md0\n/dev/mapper/crypt0' "$(lvm_candidates | cut -d: -f1)"
echo 'md2 : active raid1' > "$MDSTAT"
eq "candidates, a partition in a pending array" $'/dev/sda1\n/dev/md0\n/dev/mapper/crypt0' "$(lvm_candidates | cut -d: -f1)"
RAIDARRAYS=()

# an opened LUKS device on a volume of the group itself
lunar
echo '/dev/mapper/crypt1 other' >> "$T/free"
echo '/dev/mapper/crypt1 /dev/mapper/crypt1 crypt' > "$T/users"
printf '/dev/mapper/crypt1 %s\n' '/dev/mapper/crypt1 crypt' '/dev/lunar/home lvm' \
  '/dev/sda1 part' '/dev/sda disk' > "$T/stack"
eq "not inside its own group" /dev/sda2 "$(lvm_candidates u1 | cut -d: -f1)"
eq "for another group" $'/dev/sda2\n/dev/mapper/crypt1' "$(lvm_candidates u2 | cut -d: -f1)"
eq "for a new group" $'/dev/sda2\n/dev/mapper/crypt1' "$(lvm_candidates | cut -d: -f1)"

# --------------------------------------------------------------- new group
lunar
echo '/dev/sda3 part' >> "$T/free"
answer 'New group' 1bad lunar Lunar '' /dev/sda2,/dev/sda3
lvm_setup
eq "new group: messages" 'msgbox: Use a letter first, then letters, digits or _, 32 characters at most.
msgbox: There is already a volume group called lunar.
msgbox: Select at least one.' "$(grep ^msgbox "$T/shown")"
eq "new group: first name" '  lunar1' "$(grep -A1 -m1 ^inputbox "$T/shown" | tail -n 1)"
eq "new group: commands" \
  $'wipefs -a /dev/sda2\nwipefs -a /dev/sda3\nvgcreate -y Lunar /dev/sda2 /dev/sda3\nblock_devices rescan' "$(calls)"

for ans in - lunar1; do
  lunar
  answer 'New group' $ans -
  lvm_setup
  eq "Cancel after <$ans> changes nothing" "" "$(calls)"
done
lunar
: > "$T/free"
answer 'New group' lunar 'Add disk'
lvm_setup
eq "no partitions, twice" 2 \
  "$(grep -cxF 'msgbox: There are no unused partitions. Create one first (step P).' "$T/shown")"

# --------------------------------------------------------------- questions
for CASE in 'ext4 an' 'xfs an' 'btrfs a' 'vfat a' 'swap a'; do
  for CONFIRM_CASE in on off; do
    lunar
    CONFIRM=$CONFIRM_CASE
    echo "/dev/sda2 ${CASE% *}" > "$T/blkid"
    answer lunar 'Add disk' /dev/sda2 no
    lvm_setup
    eq "$CASE, CONFIRM=$CONFIRM: question" "yesno defaultno: /dev/sda2 contains ${CASE#* } ${CASE% *} filesystem. Adding it to a volume group erases everything on it. Continue?" \
      "$(grep ^yesno "$T/shown")"
    eq "$CASE, CONFIRM=$CONFIRM: No" "" "$(calls)"
  done
done
answer lunar 'Add disk' /dev/sda2 yes
lvm_setup
eq "add a disk" $'wipefs -a /dev/sda2\nvgextend -y --devices /dev/sda1 --devices /dev/sda2 lunar /dev/sda2\nblock_devices rescan' "$(calls)"

# conflicting signatures: blkid says nothing
lunar
printf '/dev/sda2 %s\n' vfat vfat ext4 > "$T/wipefs"
answer lunar 'Add disk' /dev/sda2 no
lvm_setup
eq "silent blkid: question" 'yesno defaultno: /dev/sda2 contains a vfat filesystem. Adding it to a volume group erases everything on it. Continue?' \
  "$(grep ^yesno "$T/shown")"
eq "silent blkid: No" "" "$(calls)"

MIXED='yesno defaultno: Part of volume group lunar would not be encrypted. Continue?'
for ENCRYPTED in /dev/sda1 /dev/sda2 both none; do
  lunar
  for dev in /dev/sda1 /dev/sda2; do
    if [ $ENCRYPTED == $dev ] || [ $ENCRYPTED == both ]; then
      printf '%s\n' "$dev $dev part" "$dev /dev/mapper/crypt5 crypt" >> "$T/stack"
    fi
  done
  answer lunar 'Add disk' /dev/sda2 no
  lvm_setup
  case $ENCRYPTED in
    both|none) eq "encrypted: $ENCRYPTED" "" "$(grep ^yesno "$T/shown")" ;;
    *)
      eq "encrypted: $ENCRYPTED" "$MIXED" "$(grep ^yesno "$T/shown")"
      eq "encrypted: $ENCRYPTED, No" "" "$(calls)"
      ;;
  esac
done

# ------------------------------------------------------------------- sizes
while IFS='|' read -r size option; do
  lunar
  answer lunar 'New volume' Home "$size"
  lvm_setup
  if [ -n "$option" ]; then
    eq "size <$size>" "lvcreate -y -W y --devices /dev/sda1 $option -n Home lunar"$'\nblock_devices rescan' "$(calls)"
  else
    eq "size <$size>: message" 'msgbox: Enter a whole number from 1 to 5.' "$(grep ^msgbox "$T/shown")"
    eq "size <$size>: nothing done" "" "$(calls)"
  fi
done << 'ROWS'
1|-L 1g
4|-L 4g
5|-l 100%FREE
=|-l 100%FREE
0|
6|
-1|
08|
1.5|
2G|
abc|
|
18446744073709551617|
ROWS
lunar
answer lunar 'New volume' home my-lv -
lvm_setup
eq "volume names" 'msgbox: lunar already has a volume called home.
msgbox: Use a letter first, then letters, digits or _, 32 characters at most.' "$(grep ^msgbox "$T/shown")"
eq "Cancel at the name" "" "$(calls)"
for free in $((GB - 1)) $GB; do
  lunar
  echo "u1:lunar:$((10 * GB)):$free:0" > "$T/vg"
  answer lunar 'New volume'
  lvm_setup
  eq "$free bytes free" "$([ $free == $GB ] || echo 'msgbox: There is less than 1 GB free in this group.')" \
    "$(grep ^msgbox "$T/shown")"
done

# ---------------------------------------------------------------- deleting
QUESTION='yesno defaultno: Delete volume group lunar with its volumes home, root and everything on them?'
for CONFIRM_CASE in on off; do
  lunar
  CONFIRM=$CONFIRM_CASE
  answer lunar home no 'Delete group' no
  lvm_setup
  eq "delete: questions, CONFIRM=$CONFIRM" \
    $'yesno defaultno: Delete volume home (1.5 GB) and everything on it?\n'"$QUESTION" "$(grep ^yesno "$T/shown")"
  eq "delete: No, CONFIRM=$CONFIRM" "" "$(calls)"
done
answer lunar home yes
lvm_setup
eq "delete a volume: no message" "" "$(grep ^msgbox "$T/shown")"
eq "delete a volume" $'lvremove -y -S lv_uuid=l2\nblock_devices rescan' "$(calls)"
lunar
echo "u1 /dev/sdb1:$GB" >> "$T/pv"
answer lunar 'Delete group' yes
lvm_setup
eq "delete a group" $'vgremove -y -S vg_uuid=u1\npvremove -y /dev/sda1 /dev/sdb1\nblock_devices rescan' "$(calls)"
eq "delete a group: no message" "" "$(grep ^msgbox "$T/shown")"
lunar
: > "$T/lv"
answer lunar 'Delete group' no
: > "$T/shown"
lvm_setup
eq "a group without volumes" 'yesno defaultno: Delete volume group lunar?' "$(grep ^yesno "$T/shown")"

# ---------------------------------------------------------------- refusals
refused()
{ # DESCRIPTION MESSAGE ANSWERS...
  answer lunar "${@:3}"
  : > "$T/shown"
  lvm_setup
  eq "$1" "msgbox: $2" "$(grep -E '^(msgbox|yesno)' "$T/shown")"
  eq "$1: nothing done" "" "$(calls)"
}
for CHOICE in home 'Delete group'; do
  lunar
  printf '/dev/lunar/home %s\n' '/dev/mapper/crypt4 crypt' '/dev/mapper/crypt3 crypt' \
    '/dev/mapper/lunar-home lvm' > "$T/users"
  refused "$CHOICE, open" 'Volume home is open as crypt3. Close it first (step Y).' "$CHOICE"
  PARTITIONS=( /dev/lunar/home2:/srv:ext4 /dev/lunar/home:/home:ext4:defaults:2::-F:yes )
  refused "$CHOICE, in step M" \
    'Volume home is selected in step M (/home). Unassign it there first.' "$CHOICE"
done

# a pool with thin volumes, one of them a snapshot of another; an origin with
# a snapshot; a volume outside the pool that a thin volume is based on
family()
{
  lunar
  printf "u1 %s:$GB:active:%s\n" pl:pool '' t1:thin1 /dev/lunar/thin1 t2:Thin2 /dev/lunar/Thin2 \
    or:origin /dev/lunar/origin sn:snap /dev/lunar/snap ex:ext /dev/lunar/ext \
    t3:based /dev/lunar/based > "$T/lv"
  printf '%s\n' 't1 pl:' 't2 pl:t1' 'sn :or' 't3 pl:ex' > "$T/on"
}
OTHERS='is used by other volumes:'
while IFS='|' read -r name uuid users; do
  family
  refused "delete $name" "Volume $name $OTHERS $users. Delete them first." "$name"
  lvm_remove_volume "$uuid" < /dev/null 2> "$T/err"; eq "remove $name: fails" 1 $?
  eq "remove $name: says why" "It is used by other volumes: $users." "$(cat "$T/err")"
  eq "remove $name: nothing done" "" "$(calls)"
done << 'ROWS'
pool|pl|Thin2, based, thin1
origin|or|snap
ext|ex|based
ROWS
family
echo 'sn :t1' >> "$T/on"
sed '/^sn :or/d' "$T/on" > "$T/new"; mv "$T/new" "$T/on"
refused "a thin volume with a snapshot outside the pool" "Volume thin1 $OTHERS snap. Delete them first." thin1
# based on a volume that is in a pool of its own: another thin pool, or a cache
while IFS=" " read -r name uuid pool; do
  family
  printf "u1 %s:$GB:active:%s\n" $uuid:$name /dev/lunar/$name t9:other /dev/lunar/other >> "$T/lv"
  printf '%s\n' "$uuid $pool:" "t9 pl:$uuid" >> "$T/on"
  refused "delete $name" "Volume $name $OTHERS other. Delete them first." "$name"
  lvm_remove_volume "$uuid" < /dev/null 2> /dev/null; eq "remove $name: fails" 1 $?
  eq "remove $name: nothing done" "" "$(calls)"
done << 'ROWS'
thin4 t4 p2
cached ca cp
ROWS
for CASE in thin1:t1 Thin2:t2 snap:sn based:t3; do
  family
  answer lunar "${CASE%:*}" yes
  lvm_setup
  eq "delete ${CASE%:*}" "lvremove -y -S lv_uuid=${CASE#*:}"$'\nblock_devices rescan' "$(calls)"
done
family
answer lunar 'Delete group' yes
lvm_setup
eq "a group with a pool: question" 'yesno defaultno: Delete volume group lunar with its volumes Thin2, based, ext, origin, pool, snap, thin1 and everything on them?' \
  "$(grep -E '^(msgbox|yesno)' "$T/shown")"
eq "a group with a pool" $'vgremove -y -S vg_uuid=u1\npvremove -y /dev/sda1\nblock_devices rescan' "$(calls)"
family
PARTITIONS=( /dev/lunar/thin1:/srv:ext4 )
refused "a thin volume in step M" 'Volume thin1 is selected in step M (/srv). Unassign it there first.' 'Delete group'
refused "its pool" "Volume pool $OTHERS Thin2, based, thin1. Delete them first." pool

# a lookup that fails isn't "nothing there"
lunar
echo lvs > "$T/broken"
lvm_delete_volume "l2:home:$GB:active:/dev/lunar/home"
eq "failed lookup, volume" "msgbox: The volumes that use home could not be determined, so it was not deleted. See $LOG." "$(shown)"
lvm_remove_volume l2 < /dev/null 2> /dev/null; eq "failed lookup: remove fails" 1 $?
eq "failed lookup, volume: nothing done" "" "$(calls)"
refused "failed lookup, group" "The volumes of volume group lunar could not be determined, so it was not deleted. See $LOG." 'Delete group'
lunar
lvm_remove_volume gone < /dev/null 2> /dev/null; eq "a volume LVM doesn't list" 1 $?
eq "a volume LVM doesn't list: nothing done" "" "$(calls)"

EXPORTED="Volume group lunar is exported. It can't be changed here."
lunar
echo "u1:lunar:$GB:0:0:exported" > "$T/vg"
refused "exported" "$EXPORTED"
: > "$T/shown"
lvm_delete_group u1 lunar
eq "exported with the menu open" "msgbox: $EXPORTED" "$(shown)"
lvm_remove_group u1 < /dev/null 2> "$T/err"; eq "remove an exported group: fails" 1 $?
eq "remove an exported group: message" "The group was not removed." "$(cat "$T/err")"
eq "remove an exported group: no pvremove" "vgremove -y -S vg_uuid=u1" "$(calls)"

lunar
refused "a disk of the group" 'To take a disk out of a group, use the shell (vgreduce).' /dev/sda1
echo "u1:lunar:$GB:0:1" > "$T/vg"
refused "incomplete" "Volume group lunar is incomplete, a disk is missing. It can't be changed here."

# names step M takes, typed by hand
for NAME in /dev/dm-1 "$T/by-id" /dev/mapper/lunar-home; do
  for CHOICE in home 'Delete group'; do
    lunar
    PARTITIONS=( "$T/none:/srv:ext4" /dev/dm-9:/opt:ext4 "$NAME:/home:ext4:defaults:2::-F:yes" )
    refused "$CHOICE, in step M as $NAME" \
      'Volume home is selected in step M (/home). Unassign it there first.' "$CHOICE"
  done
  lvm_mount_point /dev/lunar/root > /dev/null; eq "root isn't $NAME" 1 $?
done
lunar
PARTITIONS=( "$T/none:/srv:ext4" )
lvm_mount_point "$T/other" > /dev/null; eq "devices that don't exist aren't the same" 1 $?
lvm_mount_point '' > /dev/null; eq "no device has no mount point" 1 $?

# ---------------------------------------------------------------- failures
failure()
{ # COMMAND WHAT ANSWERS...
  lunar
  echo "$1" > "$T/fail"
  answer lunar "${@:3}"
  lvm_setup
  eq "$1 fails: message" "msgbox: $2 failed:

$(seq 2 9 | sed "s/^/$1 error /")

The full output is in $LOG." "$(sed -n '/^msgbox/,/^The full/p' "$T/shown")"
  eq "$1 fails: log" "$1 error 1" "$(grep -m1 error "$LOG")"
  eq "$1 fails: the last commands" "$1"$'\nblock_devices' "$(tail -n 2 "$T/calls" | cut -d' ' -f1)"
}
failure wipefs 'Adding a disk to volume group lunar' 'Add disk' /dev/sda2
failure vgextend 'Adding a disk to volume group lunar' 'Add disk' /dev/sda2
failure lvcreate 'Creating volume new' 'New volume' new 2
failure lvremove 'Deleting volume home' home yes
failure vgremove 'Deleting volume group lunar' 'Delete group' yes

# LVM reports success but removed nothing
for CASE in 'home|volume home|The volume was not removed.' 'Delete group|volume group lunar|The group was not removed.'; do
  IFS='|' read -r CHOICE WHAT WHY <<< "$CASE"
  lunar
  : > "$T/keep"
  answer lunar "$CHOICE" yes
  lvm_setup
  eq "$WHAT stays: message" "msgbox: Deleting $WHAT failed:

$WHY

The full output is in $LOG." "$(sed -n '/^msgbox/,/^The full/p' "$T/shown")"
  eq "$WHAT stays: no pvremove" "" "$(grep pvremove "$T/calls")"
done
lunar
: > "$T/then-broken"
lvm_remove_group u1 < /dev/null 2> "$T/err"; eq "unknown whether the group is gone" 1 $?
eq "unknown whether the group is gone: message" "It could not be checked whether the group was removed." "$(tail -n 1 "$T/err")"
eq "unknown whether the group is gone: no pvremove" "vgremove -y -S vg_uuid=u1" "$(calls)"
lunar
: > "$T/then-broken"
lvm_remove_volume l2 < /dev/null 2> "$T/err"; eq "unknown whether the volume is gone" 1 $?
eq "unknown whether the volume is gone: message" "It could not be checked whether the volume was removed." "$(tail -n 1 "$T/err")"

lunar
echo pvremove > "$T/fail"
answer lunar 'Delete group' yes
lvm_setup
eq "pvremove fails: message" "msgbox: Deleting volume group lunar failed:

$(seq 3 9 | sed 's/^/pvremove error /')
The group is deleted, but its disks could not be cleared.

The full output is in $LOG." "$(sed -n '/^msgbox/,/^The full/p' "$T/shown")"

# without the disks of the group its name could mean another group
for BROKEN in pvs none; do
  lunar
  if [ $BROKEN == none ]; then : > "$T/pv"; else echo pvs > "$T/broken"; fi
  for CASE in 'lvm_create_volume u1 lunar new -L 1g' 'lvm_extend_group u1 lunar /dev/sda2' 'lvm_remove_group u1'; do
    IFS=' ' read -r -a COMMAND <<< "$CASE"
    "${COMMAND[@]}" < /dev/null 2> "$T/err"; eq "$CASE without disks ($BROKEN) fails" 1 $?
    eq "$CASE without disks ($BROKEN): message" "The disks of the group could not be found." "$(cat "$T/err")"
  done
  eq "without disks ($BROKEN): nothing done" "" "$(calls)"
done

for f in lvm_wipe lvm_remove_volume lvm_remove_group; do
  reset
  $f '' < /dev/null; eq "$f of nothing fails" 1 $?
  eq "$f of nothing does nothing" "" "$(calls)"
done

# without -qq they print a line of their own about damaged metadata
eq "queries of LVM without -qq" "" \
  "$(grep -nE '(^|[^a-z_])(pvs|lvs|vgs) -' "$HERE"/../../lunar-install/lib/*.lunar | grep -vE ' -qq |vgs -o vg_name,vg_uuid,pv_name shows')"

[ $FAILED == 0 ] && echo PASS
exit $FAILED
