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

for lib in dialogs storage filesystems lvm; do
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
# vg:     "UUID:NAME:SIZE:FREE:MISSING" lines
# lv:     "GROUP_UUID UUID:NAME:SIZE:ACTIVE:PATH" lines
# pv:     "GROUP_UUID DEV:SIZE" lines
# free:   "DEV KIND" lines, unused devices of the installer's list
# size:   "DEV BYTES" lines, 1 GB for others
# blkid:  "DEV TYPE" lines
# stack:  "DEV NAME TYPE" lines, what is below DEV, itself first
# users:  "DEV NAME TYPE" lines, what is on DEV, itself last
# fail:   a command line starting with this text fails
reset()
{
  local f
  for f in calls vg lv pv free size blkid stack users fail answers shown log; do : > "$T/$f"; done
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

vgs()
{
  local id=''
  if [[ $* == *-S* ]]; then id=$(selected vg_uuid "$@") || return 5; fi
  grep "^$id" "$T/vg" | sed 's/^/  /'
}
lvs() { local id; id=$(selected vg_uuid "$@") && of lv "$id" | sed 's/^/  /'; }
pvs()
{
  local id
  if [[ $* == *-S* ]]; then
    id=$(selected vg_uuid "$@") && of pv "$id" | sed 's/^/  /'
  else
    awk -v d="${*: -1}" '{ split($2, a, ":") } a[1] == d { print "  " $1 }' "$T/pv"
  fi
}
for cmd in vgcreate vgextend vgremove lvcreate lvremove pvremove wipefs; do
  eval "$cmd() { called $cmd \"\$@\"; }"
done
blockdev() { of size "$2" || echo $GB; }
blkid() { of blkid "${*: -1}"; }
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
eq "delete a volume" $'lvremove -y -S lv_uuid=l2\nblock_devices rescan' "$(calls)"
lunar
echo "u1 /dev/sdb1:$GB" >> "$T/pv"
answer lunar 'Delete group' yes
lvm_setup
eq "delete a group" $'vgremove -y -S vg_uuid=u1\npvremove -y /dev/sda1 /dev/sdb1\nblock_devices rescan' "$(calls)"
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
lunar
refused "a disk of the group" 'To take a disk out of a group, use the shell (vgreduce).' /dev/sda1
echo "u1:lunar:$GB:0:1" > "$T/vg"
refused "incomplete" "Volume group lunar is incomplete, a disk is missing. It can't be changed here."
ln -s "$T/log" "$T/alias"
PARTITIONS=( "$T/alias:/srv:ext4" )
eq "another name of the same device" /srv "$(lvm_mount_point "$T/log")"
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
failure pvremove 'Deleting volume group lunar' 'Delete group' yes

for f in lvm_wipe lvm_remove_volume lvm_remove_group; do
  reset
  $f '' < /dev/null; eq "$f of nothing fails" 1 $?
  eq "$f of nothing does nothing" "" "$(calls)"
done

[ $FAILED == 0 ] && echo PASS
exit $FAILED
