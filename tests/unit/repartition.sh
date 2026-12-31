#!/usr/bin/env bash
# Unit tests of steps P, M and C (lunar-install/lib/partitions.lunar and
# keymaps.lunar): bash tests/unit/repartition.sh
# No root and no devices: the storage commands are functions that log their
# arguments to $T/calls and read a model from $T. The dialog takes its answers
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
RED='\Z1'
GREEN='\Z2'

for lib in dialogs block_devices storage filesystems luks lvm express_mkpart partitions keymaps; do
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
# users: "DEV NAME TYPE" lines, what storage_users prints for DEV
# vg:    "UUID:NAME:SIZE:FREE:MISSING:EXPORTED" lines
# pv:    "DEV UUID" lines
# lv:    "UUID NAME ACTIVE PATH" lines
# close: what storage_close_disk prints; it fails when there is something
# gone:  devices that disappear when the disk is closed
reset()
{
  local f
  for f in users vg pv lv close gone refuse calls shown answers log; do : > "$T/$f"; done
  for f in sda1 sda2 sda3 sdb1 crypt0 root; do : > "$T/$f"; done
  STEP=3 S_OK=$RED L_OK=$RED T_OK=$RED P_OK= DONE_PARTITIONING= CONFIRM=on
  PASSPHRASE= PASSPHRASE_KEYMAP= KEYMAP= C_OK=
  unset PARTITIONS ROOT BOOT SWAPFILE SWAPSIZE SWAP_ENABLED
  EXPRESS_RESULT=done
}
# a selection made in step M, with everything after it allowed
selected()
{
  PARTITIONS=( "$T/sda1:/boot:ext4:defaults:2::-F:yes" "$T/sda2:/:ext4:defaults:1::-F:yes" )
  ROOT=$T/sda2 BOOT=$T/sda1 SWAPFILE=/swapfile SWAPSIZE=512
  STEP=7 S_OK=$GREEN L_OK=$GREEN T_OK= DONE_PARTITIONING=1
}
# crypt0 on sda1 with group lunar
encrypted()
{
  printf '%s\n' '/dev/sda /dev/mapper/lunar-root lvm' '/dev/sda /dev/mapper/lunar-home lvm' \
    '/dev/sda /dev/mapper/crypt0 crypt' '/dev/sda /dev/sda1 part' '/dev/sda /dev/sda disk' > "$T/users"
  echo 'u1:lunar:0:0:0:' > "$T/vg"
  echo '/dev/mapper/crypt0 u1' > "$T/pv"
  printf '%s\n' 'u1 root active /dev/lunar/root' 'u1 home active /dev/lunar/home' > "$T/lv"
}
Q_ENCRYPTED='/dev/sda holds volume group lunar (home, root) and encrypted device crypt0. They will be closed first. Continue?'
Q_OLD='Are you certain that you want to run cfdisk on /dev/sda? (This will erase any partition selection you might have already performed)'

called() { local IFS=' '; echo "$*" >> "$T/calls"; }
storage_users() { awk -v d="$1" '$1 == d { print $2 " " $3 }' "$T/users"; }
lvm_groups() { cat "$T/vg"; }
lvm_disks() { awk -v u="$1" '$2 == u { print $1 ":1" }' "$T/pv"; }
lvm_volumes() { awk -v u="$1" '$1 == u { print "x:" $2 ":1:" $3 ":" $4 }' "$T/lv" | sort -t: -k2,2; }
lvm_group_of()
{
  local UUID
  UUID=$(awk -v d="$1" '$1 == d { print $2; exit }' "$T/pv")
  if [ "$2" == vg_name ]; then
    awk -F: -v u="$UUID" '$1 == u { print $2 }' "$T/vg"
  else
    echo "$UUID"
  fi
}
storage_close_disk()
{
  local f
  called close "$@"
  for f in $(cat "$T/gone"); do rm -f "$f"; done
  cat "$T/close" >&2
  [ ! -s "$T/close" ]
}
vgchange() { called vgchange "$@"; }
udevadm() { return 1; }
hdparm() { :; }
storage_stack() { return 1; }
localectl() { [ "$1" != list-keymaps ] || printf '%s\n' defkeymap sv-latin1 us; }
for tool in cfdisk fdisk parted; do
  eval "$tool() { called $tool \"\$@\" \"\${#PARTITIONS[@]}\"; }"
done
# refuse: why the disk can't be erased, or empty
express_check_disk()
{
  eq "the check gets the disk" /dev/sda "$DISK" >&2
  [ ! -s "$T/refuse" ] || { cat "$T/refuse"; return 1; }
}
express_mkpart()
{
  called express_mkpart "$@" "${#PARTITIONS[@]}"
  case $EXPRESS_RESULT in
    cancel) return 1 ;;
    failed)
      unset PARTITIONS ROOT BOOT SWAPFILE SWAPSIZE SWAP_ENABLED DONE_PARTITIONING
      S_OK=$RED L_OK=$RED T_OK=$RED STEP=3
      msgbox "It failed."
      return 1
      ;;
  esac
  PARTITIONS=( "$T/sda3:/:ext4:defaults:1::-F:yes" )
  ROOT=$T/sda3 BOOT=$T/sda3 SWAPFILE=/swapfile DONE_PARTITIONING=1
  S_OK=$GREEN L_OK= T_OK= STEP=6
}
block_devices()
{
  case $1 in
    listall|list) [ "$2" != disk ] || echo /dev/sda ;;
    *) called block_devices "$@" ;;
  esac
}
menu_list_targets() { :; }

# answers: one per line; "-" is Cancel or No, "esc" Esc
answer() { printf '%s\n' "$@" > "$T/answers"; }
dlg()
{
  local kind='' title='' flags='' text ans
  while [ -z "$kind" ]; do
    case $1 in
      --msgbox|--yesno|--inputbox|--menu|--infobox) kind=${1#--} ;;
      --title) title=$2; shift ;;
      --default-item|--ok-label|--cancel-label) shift ;;
      --defaultno) flags=" defaultno" ;;
    esac
    shift
  done
  text=$1
  [ "$kind" != infobox ] || return 0
  echo "$kind$flags: $title${title:+|}$text" >> "$T/shown"
  [ "$kind" != msgbox ] || return 0
  if [ ! -s "$T/answers" ]; then echo "UNEXPECTED" >> "$T/shown"; return 1; fi
  ans=$(head -n 1 "$T/answers")
  sed 1d "$T/answers" > "$T/rest"
  mv "$T/rest" "$T/answers"
  case $kind,$ans in
    *,-) return 1 ;;
    *,esc) return 255 ;;
    yesno,*) return 0 ;;
    *) echo "$ans" ;;
  esac
}
calls() { cat "$T/calls"; }
yesnos() { grep '^yesno' "$T/shown"; }
messages() { sed -n '/^msgbox: /,$p' "$T/shown"; }
state() { echo "$STEP <$S_OK> <$L_OK> <$T_OK> <$P_OK>"; }
selection() { local IFS=' '; echo "${PARTITIONS[*]}|$ROOT|$BOOT|$SWAPFILE|$SWAPSIZE|$SWAP_ENABLED"; }
answers_used()
{ # DESCRIPTION
  eq "$1: answers used" "" "$(cat "$T/answers")"
  eq "$1: no other question" "" "$(grep UNEXPECTED "$T/shown")"
}

# ----------------------------------------------------------------- wording
eq "join 1" "a" "$(partition_join a)"
eq "join 2" "a and b" "$(partition_join a b)"
eq "join 3" "a, b and c" "$(partition_join a b c)"

reset
encrypted
eq "question" "$Q_ENCRYPTED" "$(partition_use_question /dev/sda)"
echo '/dev/sdb2 u1' >> "$T/pv"
eq "question, a disk elsewhere" "${Q_ENCRYPTED% Continue?} Volume group lunar also uses /dev/sdb2: erasing /dev/sda can destroy all its volumes. Continue?" \
  "$(partition_use_question /dev/sda)"
echo '/dev/sdc1 u1' >> "$T/pv"
eq "question, two disks elsewhere" "${Q_ENCRYPTED% Continue?} Volume group lunar also uses /dev/sdb2 and /dev/sdc1: erasing /dev/sda can destroy all its volumes. Continue?" \
  "$(partition_use_question /dev/sda)"

# LUKS on a volume that is on the other disk is closed as well
echo '/dev/lunar/home /dev/mapper/crypt10 crypt' >> "$T/users"
echo '/dev/lunar/home /dev/mapper/crypt9 crypt' >> "$T/users"
eq "question, LUKS on a volume elsewhere" \
  "/dev/sda holds volume group lunar (home, root), encrypted device crypt0, encrypted device crypt9 and encrypted device crypt10." \
  "$(partition_use_question /dev/sda | sed 's/ They will.*//')"

reset
printf '%s\n' '/dev/sda /dev/sda2 part' '/dev/sda /dev/sda1 part' '/dev/sda /dev/sda disk' > "$T/users"
eq "nothing in use" "" "$(partition_use_question /dev/sda)"
printf '%s\n' 'u1:lunar:0:0:0:' 'u2:data:0:0:0:' 'u3:lunar:0:0:0:' > "$T/vg"
printf '%s\n' '/dev/sda1 u1' '/dev/sda2 u2' > "$T/pv"
echo 'u2 d1 active /dev/data/d1' > "$T/lv"
eq "groups by name, one without volumes" "/dev/sda holds volume group data (d1) and volume group lunar. They will be closed first. Continue?" \
  "$(partition_use_question /dev/sda)"
printf '%s\n' '/dev/sda1 u1' '/dev/sda2 u1' > "$T/pv"
eq "a group on two partitions" "/dev/sda holds volume group lunar. They will be closed first. Continue?" \
  "$(partition_use_question /dev/sda)"
printf '%s\n' '/dev/sda1 u1' '/dev/sda2 u3' > "$T/pv"
eq "two groups with one name" "/dev/sda holds volume group lunar and volume group lunar. They will be closed first. Continue?" \
  "$(partition_use_question /dev/sda)"

# a group on a volume of another: its disk is on this disk, under either name
for NAME in /dev/mapper/my--vg-v1 /dev/my-vg/v1; do
  reset
  printf '%s\n' '/dev/sda /dev/mapper/my--vg-v1 lvm' '/dev/sda /dev/sda1 part' > "$T/users"
  printf '%s\n' 'u1:my-vg:0:0:0:' 'u2:inner:0:0:0:' > "$T/vg"
  printf '%s\n' '/dev/sda1 u1' "$NAME u2" > "$T/pv"
  # pvs takes both names, and prints one
  lvm_disks() { [ "$1" == u1 ] && echo /dev/sda1:1 || echo "$NAME:1"; }
  [ "$NAME" == /dev/mapper/my--vg-v1 ] || echo '/dev/mapper/my--vg-v1 u2' >> "$T/pv"
  echo 'u1 v1 active /dev/my-vg/v1' > "$T/lv"
  eq "a group on a volume ($NAME)" "/dev/sda holds volume group inner and volume group my-vg (v1). They will be closed first. Continue?" \
    "$(partition_use_question /dev/sda)"
done

lvm_disks() { awk -v u="$1" '$2 == u { print $1 ":1" }' "$T/pv"; }

# ------------------------------------------------------------ No, and Cancel
for CONFIRM_IS in on off; do
  for PROG_IS in express_mkpart cfdisk fdisk parted; do
    for REPLY_IS in - esc; do
      W="$PROG_IS, CONFIRM=$CONFIRM_IS, <$REPLY_IS>"
      reset
      encrypted
      selected
      CONFIRM=$CONFIRM_IS
      BEFORE="$(selection) $(state)"
      answer /dev/sda $PROG_IS "$REPLY_IS"
      partition_discs
      answers_used "$W"
      eq "$W: question" "yesno defaultno: $Q_ENCRYPTED" "$(yesnos)"
      eq "$W: nothing done" "" "$(calls)"
      eq "$W: nothing changed" "$BEFORE" "$(selection) $(state)"
    done
  done
done
for REPLIES in - '/dev/sda|-' '/dev/sda|cfdisk|-'; do
  reset
  selected
  BEFORE="$(selection) $(state)"
  answer ${REPLIES//|/$'\t'}
  partition_discs
  answers_used "Cancel <$REPLIES>"
  eq "Cancel <$REPLIES>: nothing done" "" "$(calls)"
  eq "Cancel <$REPLIES>: nothing changed" "$BEFORE" "$(selection) $(state)"
done

# ----------------------------------------------------- can't be erased
for CONFIRM_IS in on off; do
  W="can't be erased, CONFIRM=$CONFIRM_IS"
  reset
  encrypted
  selected
  CONFIRM=$CONFIRM_IS
  echo "/dev/sda can't be erased: it is mounted." > "$T/refuse"
  BEFORE="$(selection) $(state)"
  answer /dev/sda express_mkpart
  partition_discs
  answers_used "$W"
  eq "$W: no question" "" "$(yesnos)"
  eq "$W: message" "msgbox: /dev/sda can't be erased: it is mounted." "$(messages)"
  eq "$W: nothing done" "" "$(calls)"
  eq "$W: nothing changed" "$BEFORE" "$(selection) $(state)"
done
# the rest of such a disk can still be partitioned
reset
echo mounted > "$T/refuse"
answer /dev/sda cfdisk yes
partition_discs
eq "cfdisk on a disk with something mounted" "cfdisk /dev/sda 0|" "$(calls | grep ^cfdisk)|$(messages)"

# ------------------------------------------------------------- the old tools
ACTIVATE='vgchange -ay -S vg_uuid=u1'
for PROG_IS in cfdisk fdisk parted; do
  reset
  encrypted
  selected
  echo 'u4:broken:0:0:1:' >> "$T/vg"
  echo 'u5:away:0:0:0:exported' >> "$T/vg"
  SWAP_ENABLED=1
  answer /dev/sda $PROG_IS yes yes
  partition_discs
  answers_used "$PROG_IS"
  eq "$PROG_IS: questions" "yesno defaultno: $Q_ENCRYPTED
yesno: ${Q_OLD/cfdisk/$PROG_IS}" "$(yesnos)"
  eq "$PROG_IS: calls" "close /dev/sda
$PROG_IS /dev/sda 0
$ACTIVATE
block_devices rescan" "$(calls)"
  eq "$PROG_IS: selection" "|||||" "$(selection)"
  eq "$PROG_IS: locked" "4 <$RED> <$RED> <$RED> <$GREEN>" "$(state)"
  eq "$PROG_IS: no message" "" "$(messages)"
done

reset
answer /dev/sda cfdisk yes
partition_discs
answers_used "nothing in use"
eq "nothing in use: question" "yesno: $Q_OLD" "$(yesnos)"
eq "nothing in use: started" "cfdisk /dev/sda 0" "$(calls | grep ^cfdisk)"
reset
STEP=1
answer /dev/sda cfdisk yes
partition_discs
eq "an earlier step stays" 1 $STEP

reset
encrypted
CONFIRM=off
answer /dev/sda cfdisk yes
partition_discs
answers_used "CONFIRM=off"
eq "CONFIRM=off: only the new question" "yesno defaultno: $Q_ENCRYPTED" "$(yesnos)"
eq "CONFIRM=off: started" "cfdisk /dev/sda 0" "$(calls | grep ^cfdisk)"

# ------------------------------------------------------------ closing fails
for PROG_IS in cfdisk express_mkpart; do
  W="closing fails, $PROG_IS"
  reset
  encrypted
  selected
  seq 1 9 | sed 's/^/error /' > "$T/close"
  BEFORE="$(selection) $(state)"
  answer /dev/sda $PROG_IS yes yes
  partition_discs
  eq "$W: not started, active again" "close /dev/sda
$ACTIVATE
block_devices rescan" "$(calls)"
  eq "$W: nothing changed" "$BEFORE" "$(selection) $(state)"
  eq "$W: message" "msgbox: Closing what is on /dev/sda failed:

$(seq 2 9 | sed 's/^/error /')

The full output is in $LOG." "$(messages)"
  eq "$W: log" 9 "$(grep -c '^error' "$LOG")"
done

# a part of it was closed
reset
encrypted
selected
PARTITIONS+=( "$T/crypt0:/home:ext4:defaults:2::-F:no" )
echo error > "$T/close"
echo "$T/crypt0" > "$T/gone"
answer /dev/sda cfdisk yes yes
partition_discs
eq "closing fails halfway: the closed device goes" 2 ${#PARTITIONS[@]}
eq "closing fails halfway: named" "msgbox: Closed and no longer selected in step M: $T/crypt0." "$(messages | tail -n 1)"

# --------------------------------------------------------- guided layouts
for USED in yes ''; do
  W="guided${USED:+, disk in use}"
  # what comes before and after the call
  CLOSE= RESTORE=
  if [ -n "$USED" ]; then
    CLOSE="close /dev/sda"$'\n'
  fi

  reset
  [ -z "$USED" ] || encrypted
  selected
  answer /dev/sda express_mkpart $USED
  partition_discs
  answers_used "$W, done"
  eq "$W, done: the old question is skipped" "${USED:+yesno defaultno: $Q_ENCRYPTED}" "$(yesnos)"
  eq "$W, done: calls" "${CLOSE}express_mkpart /dev/sda 2
${USED:+$ACTIVATE$'\n'}block_devices rescan" "$(calls)"
  eq "$W, done: state" "6 <$GREEN> <> <> <$GREEN>" "$(state)"
  eq "$W, done: selection" "$T/sda3:/:ext4:defaults:1::-F:yes|$T/sda3|$T/sda3|/swapfile|512|" "$(selection)"
  eq "$W, done: no message" "" "$(messages)"

  for BEFORE in selected ''; do
    reset
    [ -z "$USED" ] || encrypted
    $BEFORE
    EXPRESS_RESULT=failed
    answer /dev/sda express_mkpart $USED
    partition_discs
    eq "$W, failed <$BEFORE>: calls" "${USED:+$ACTIVATE$'\n'}block_devices rescan" "$(calls | awk 'seen; /^express/ { seen = 1 }')"
    eq "$W, failed <$BEFORE>: state" "3 <$RED> <$RED> <$RED> <>" "$(state)"
    eq "$W, failed <$BEFORE>: one message" "msgbox: It failed." "$(messages)"
  done

  reset
  [ -z "$USED" ] || encrypted
  selected
  KEPT="$(selection) $(state)"
  EXPRESS_RESULT=cancel
  answer /dev/sda express_mkpart $USED
  partition_discs
  eq "$W, canceled: calls" "${CLOSE}express_mkpart /dev/sda 2${USED:+$'\n'$ACTIVATE$'\n'block_devices rescan}" "$(calls)"
  eq "$W, canceled: nothing changed" "$KEPT" "$(selection) $(state)"
  eq "$W, canceled: no message" "" "$(messages)"

  # nothing selected before: looks like a failure
  reset
  [ -z "$USED" ] || encrypted
  EXPRESS_RESULT=cancel
  answer /dev/sda express_mkpart $USED
  partition_discs
  eq "$W, canceled without a selection: state" "3 <$RED> <$RED> <$RED> <>" "$(state)"
  eq "$W, canceled without a selection: no message" "" "$(messages)"
done

# canceled after closing: records of what stays locked go
reset
encrypted
selected
PARTITIONS=( "$T/sda1:/boot:ext4:defaults:2::-F:yes" "$T/root:/:ext4:defaults:1::-F:yes"
  "$T/crypt0:swap:swap:defaults:0::-f:yes" "$T/sdb1:/home:ext4:defaults:2::-F:no" )
ROOT=$T/root SWAP_ENABLED=1
printf '%s\n' "$T/root" "$T/crypt0" > "$T/gone"
EXPRESS_RESULT=cancel
answer /dev/sda express_mkpart yes
partition_discs
eq "canceled, closed devices: the others stay" \
  "$T/sda1:/boot:ext4:defaults:2::-F:yes $T/sdb1:/home:ext4:defaults:2::-F:no||$T/sda1|/swapfile|512|" "$(selection)"
eq "canceled, closed devices: locked" "7 <$GREEN> <$RED> <$RED> <>" "$(state)"
eq "canceled, closed devices: message" "msgbox: Closed and no longer selected in step M: $T/root and $T/crypt0." "$(messages)"

# only /home is gone: / stays selected
reset
encrypted
selected
PARTITIONS+=( "$T/crypt0:/home:ext4:defaults:2::-F:no" )
echo "$T/crypt0" > "$T/gone"
EXPRESS_RESULT=cancel
answer /dev/sda express_mkpart yes
partition_discs
eq "canceled, /home closed: state" "7 <$GREEN> <$GREEN> <> <>" "$(state)"
eq "canceled, /home closed: targets" "2 $T/sda2 $T/sda1" "${#PARTITIONS[@]} $ROOT $BOOT"

# ------------------------------------------------------------------ step M
pick() { printf '%s\n' "$T/$1" "${@:2}"; }

# after partitioning again, step M unlocks everything
reset
selected
answer /dev/sda cfdisk yes
partition_discs
answer $(pick sda2 ext4 / -) -
select_partitions
eq "M after cfdisk: state" "5 <> <> <> <$GREEN>" "$(state)"
eq "M after cfdisk: targets" "$T/sda2 $T/sda2 <>" "$ROOT $BOOT <$SWAP_ENABLED>"
eq "M after cfdisk: record" "$T/sda2:/:ext4:defaults:1::-F:no" "${PARTITIONS[*]}"

# the first selection in a later step
reset
STEP=6 DONE_PARTITIONING=1
answer $(pick sda2 ext4 / -) -
select_partitions
eq "M first in step 6: S is unlocked" "5 <> <> <> <>" "$(state)"
reset
STEP=6 DONE_PARTITIONING=1
answer $(pick sda1 swap yes -) $(pick sda2 ext4 / -) -
select_partitions
eq "M with swap: state" "6 <$GREEN> <> <> <>" "$(state)"

# unassigning
reset
selected
answer "$T/sda1" -
select_partitions
eq "/boot unassigned: targets" "$T/sda2 $T/sda2" "$ROOT $BOOT"
reset
selected
answer "$T/sda2" -
select_partitions
eq "/ unassigned: targets" "|$T/sda1" "$ROOT|$BOOT"
eq "/ unassigned: locked" "7 <$GREEN> <$RED> <$RED> <>" "$(state)"
reset
selected
PARTITIONS=( "$T/sda2:/:ext4:defaults:1::-F:yes" ) BOOT=$T/sda2
answer "$T/sda2" $(pick root ext4 / -) -
select_partitions
eq "/ moved to a volume: targets" "$T/root $T/root" "$ROOT $BOOT"
eq "/ moved to a volume: allowed" "7 <$GREEN> <> <> <>" "$(state)"
answer "$T/root" $(pick sda1 swap -) -
select_partitions
eq "swap instead of /: targets" "||1" "$ROOT|$BOOT|$SWAP_ENABLED"
answer "$T/sda1" -
select_partitions
eq "swap unassigned" "0 <>" "${#PARTITIONS[@]} <$SWAP_ENABLED>"

# Cancel stores nothing, with and without a /
while IFS='|' read -r what replies; do
  for BEFORE in selected ''; do
    W="$what <$BEFORE>"
    reset
    $BEFORE
    DONE_PARTITIONING=1
    KEPT=$(selection)
    answer $(pick sda3 ${replies//,/$'\t'}) -
    select_partitions
    answers_used "$W"
    eq "$W: nothing stored" "$KEPT" "$(selection)"
    eq "$W: the device stays unused" "" "$(calls)"
  done
done << 'ROWS'
Cancel at the filesystem|-
Cancel at the mount point|ext4,-
Esc at the mount point|ext4,esc
Esc at the typed mount point|ext4,C,esc
Esc at formatting|ext4,/home,esc
Esc at formatting swap|swap,esc
Esc at the check|ext4,/home,yes,esc
ROWS

# answers of one device don't end up in the next
reset
DONE_PARTITIONING=1
answer $(pick sda1 ext4 / yes yes) $(pick sda2 ext4 C /srv/ -) $(pick sda3 xfs /home yes) -
select_partitions
answers_used "three devices"
eq "three devices: records" "$T/sda1:/:ext4:defaults:1:-c:-F:yes
$T/sda2:/srv:ext4:defaults:2::-F:no
$T/sda3:/home:xfs:defaults:2::-f:yes" "$(printf '%s\n' "${PARTITIONS[@]}")"
eq "three devices: used" "$(printf "block_devices use $T/%s\n" sda1 sda2 sda3)" "$(calls)"
reset
DONE_PARTITIONING=1 CONFIRM=off
answer $(pick sda1 ext4 /) -
select_partitions
eq "M with CONFIRM=off" "$T/sda1:/:ext4:defaults:1::-F:no" "${PARTITIONS[*]}"

# ------------------------------------------------------------------ keymap
while IFS='|' read -r what passphrase set before choice after message; do
  reset
  PASSPHRASE=$passphrase PASSPHRASE_KEYMAP=$set KEYMAP=$before
  answer "$choice"
  keymap_menu
  eq "keymap, $what" "$after|${message:+msgbox: $message}" "$KEYMAP|$(messages)"
done << 'ROWS'
no passphrase||||sv-latin1|sv-latin1|
no passphrase, another before|||us|sv-latin1|sv-latin1|
another|lunar123|us|us|sv-latin1|sv-latin1|Your passphrase was set with keymap us. At boot you will type it with sv-latin1.
the same|lunar123|us|us|us|us|
back to the same|lunar123|us|sv-latin1|us|us|
none chosen before|lunar123|||sv-latin1|sv-latin1|Your passphrase was set with keymap defkeymap. At boot you will type it with sv-latin1.
none chosen before, the default|lunar123|||defkeymap|defkeymap|
none chosen before, the default by its other name|lunar123|||us|us|
Cancel|lunar123|us|us|-|us|
Cancel, none chosen before|lunar123|||-||
ROWS

[ $FAILED == 0 ] && echo PASS
exit $FAILED
