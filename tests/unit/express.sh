#!/usr/bin/env bash
# Unit tests of the guided layouts (lunar-install/lib/express_mkpart.lunar):
# bash tests/unit/express.sh
# No root and no devices: the storage commands are functions that log their
# arguments to $T/calls and keep a model in $T. The dialog takes its answers
# from $T/answers and logs what it showed to $T/shown.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
unset LC_ALL
FAILED=0
LOG=$T/log
MDSTAT=$T/mdstat
MEMINFO=$T/meminfo
DIALOG="dlg
--stdout"
DISK=$T/sda
GB=1073741824
PW=' lunar 123 '

for lib in dialogs storage discs filesystems luks lvm target partitions express_mkpart; do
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
# vg:   "UUID:NAME:SIZE:FREE:MISSING:" lines
# pv:   "DEV UUID NAME" lines
# open: "NAME TYPE" lines, the opened devices and active volumes on DISK
# arrays: "ARRAY DISK..." lines, the RAID arrays with the disks below them; one
#       on DISK keeps all its partitions busy
# old_md: added to arrays by the first mkpart, as udev does with old data
# mounts: "DEV MOUNTPOINTS" lines as lsblk -r prints them, [SWAP] for swap
# late: "FILE LINE" lines, added to these files by Yes at the summary
# elsewhere: active volumes on another disk of a group on DISK
# busy: how many times wipefs still finds a partition in use
# fail: this command line fails with 9 lines
reset()
{ # [bios|uefi] [DISK_MB]
  local f
  rm -f "$DISK"?*
  for f in calls vg pv open arrays old_md mounts late elsewhere fail answers shown stdin slept log; do : > "$T/$f"; done
  echo 0 > "$T/busy"
  echo "MemTotal: 2000000 kB" > "$MEMINFO"
  EFI_FIRMWARE_DIR=$T
  [ "$1" == uefi ] || EFI_FIRMWARE_DIR=$T/none
  BYTES=$(( ${2:-10240} * 1048576 ))
  PARTITIONS=( /dev/old1:/home:ext4:defaults:2::-F:no )
  ROOT=/dev/old2 BOOT=/dev/old3 SWAPFILE=/oldswap SWAPSIZE=77 SWAP_ENABLED=old
  STEP=3 S_OK=s L_OK=l T_OK=t DONE_PARTITIONING=
  PASSPHRASE= PASSPHRASE_KEYMAP= KEYMAP=us CONFIRM=on
}

called()
{
  local IFS=' '
  echo "$*" >> "$T/calls"
  if [ "$*" == "$(cat "$T/fail")" ]; then
    seq 1 9 | sed "s/^/$1 error /" >&2
    return 5
  fi
}
calls() { sed "s|$T|DIR|g" "$T/calls"; }
variables()
{
  declare -p PARTITIONS ROOT BOOT SWAPFILE SWAPSIZE SWAP_ENABLED STEP S_OK L_OK T_OK \
    DONE_PARTITIONING PASSPHRASE PASSPHRASE_KEYMAP 2>&1
}

parted()
{
  called parted "${@/#$DISK/DISK}" || return
  if [[ $3 == mkpart* ]]; then
    echo x >> "$T/made"
    cat "$T/old_md" >> "$T/arrays"
    : > "$T/old_md"
  fi
  if [[ $3 == mklabel* ]]; then
    : > "$T/made"
    rm -f "$DISK"?*
  fi
}
partprobe()
{
  local n
  called partprobe "$@" || return
  for (( n=1 ; n<=$(grep -c x "$T/made") ; n++ )); do : > "$DISK$n"; done
}
wipefs()
{
  local n
  called wipefs "$@" || return
  n=$(cat "$T/busy")
  if (( n > 0 )) && [ "${!#}" != "$DISK" ]; then echo $(( n - 1 )) > "$T/busy"; return 1; fi
  if grep -qE " $DISK( |\$)" "$T/arrays"; then echo "wipefs: ${!#}: busy" >&2; return 1; fi
  drop pv "^${!#} "
}
mdadm() { called mdadm "$@" && drop arrays "^$2 "; }
drop() { grep -v "$2" "$T/$1" > "$T/new"; mv "$T/new" "$T/$1"; }
cryptsetup()
{
  case $1 in
    close) called cryptsetup "$@" && drop open "/$2 " ;;
    *)
      cat >> "$T/stdin"; echo '|' >> "$T/stdin"
      called cryptsetup "$@" || return
      [ "$1" != open ] || echo "/dev/mapper/${!#} crypt" >> "$T/open"
      ;;
  esac
}
dmsetup() { grep -q "/$2 " "$T/open"; }
vgcreate()
{
  called vgcreate "$@" || return
  echo "new:$2:0:0:0:" >> "$T/vg"
  echo "$3 new $2" >> "$T/pv"
}
lvcreate()
{
  called lvcreate "$@" || return
  echo "/dev/mapper/${!#}-${*: -2:1} lvm" >> "$T/open"
}
vgchange() { called vgchange "$@" && drop open ' lvm$'; }
vgs() { sed 's/^/  /' "$T/vg"; }
lvs() { sed -n 's/ lvm$//p' "$T/open"; cat "$T/elsewhere"; }
pvs()
{
  case $* in
    *-S*) awk -v u="${*: -1}" '"vg_uuid=" $2 == u { print "  " $1 ":1" }' "$T/pv" ;;
    *) awk -v d="${*: -1}" -v f="$4" '$1 == d { print "  " (f == "vg_name" ? $3 : $2) }' "$T/pv" ;;
  esac
}
lsblk()
{
  if [[ $2 == *,MOUNTPOINTS ]]; then
    [ ! -e "$T/no_lsblk" ] || return 32
    lsblk_types "$@" | while IFS=' ' read -r name type; do
      echo "$name $type $(sed -n "s|^$name ||p" "$T/mounts")"
    done
  else
    lsblk_types "$@"
  fi
}
lsblk_types()
{
  local dev=${!#} f
  if [[ $1 == -*s* ]]; then
    # downwards
    case $dev in
      /dev/md*) echo "$dev raid1"; sed -n "s|^$dev ||p" "$T/arrays" | tr ' ' '\n' | sed 's/$/ disk/' ;;
      *) printf '%s part\n%s disk\n' "$dev" "${dev%[0-9]}" ;;
    esac
  elif [ "$dev" == "$DISK" ]; then
    echo "$DISK disk"
    for f in "$DISK"[0-9]; do [ ! -e "$f" ] || echo "$f part"; done
    grep -E " $DISK( |\$)" "$T/arrays" | sed 's/ .*/ raid1/'
    cat "$T/open"
  elif [ "$dev" == /dev/my-vg/home ]; then
    echo "/dev/mapper/my--vg-home lvm"
  else
    echo "$dev lvm"
  fi
}
blockdev() { called blockdev "$@" > /dev/null && echo $BYTES; }
hdparm() { echo TRIM; }
udevadm() { return 1; }
sync() { :; }
sleep() { echo sleep >> "$T/slept"; }
block_devices() { local IFS=' '; echo "block_devices $* ${#PARTITIONS[@]}" >> "$T/calls"; }
# device nodes below /dev can't be made here
eval "real_$(declare -f express_wait)"
express_wait() { [[ $1 == /dev/* ]] || real_express_wait "$@"; }

# answers: one per line; "-" is Cancel or No, "=" the prefilled text
answer() { printf '%s\n' "$@" > "$T/answers"; }
dlg()
{
  local kind='' title='' flags='' text ans file line
  while [ -z "$kind" ]; do
    case $1 in
      --msgbox|--yesno|--inputbox|--passwordbox|--menu) kind=${1#--} ;;
      --title) title=$2; shift ;;
      --default-item) flags+=" [$2]"; shift ;;
      --defaultno) flags+=" defaultno" ;;
    esac
    shift
  done
  text=$1
  shift 3
  echo "$kind$flags: $title${title:+|}$text" >> "$T/shown"
  [ "$kind" != msgbox ] || return 0
  if [ ! -s "$T/answers" ]; then echo "UNEXPECTED" >> "$T/shown"; return 1; fi
  ans=$(head -n 1 "$T/answers")
  sed 1d "$T/answers" > "$T/rest"
  mv "$T/rest" "$T/answers"
  case $kind,$ans in
    *,-) return 1 ;;
    yesno,*)
      while IFS=' ' read -r file line; do echo "$line" >> "$T/$file"; done < "$T/late"
      return 0
      ;;
    inputbox,=) echo "$1" ;;
    *) echo "$ans" ;;
  esac
}
questions()
{ # LAYOUT [SIZE]: the answers up to the summary
  case $1 in
    encrypted) printf '%s\n' "$1" "$PW" "$PW" ;;
    encrypted-lvm) printf '%s\n' "$1" "$PW" "$PW" "${2:-=}" ;;
    lvm) printf '%s\n' "$1" "${2:-=}" ;;
    *) echo "$1" ;;
  esac
}
start()
{ # LAYOUT [SIZE]
  answer $(questions "$@") yes
  express_mkpart "$DISK"
}
# the steps as a guided layout that worked leaves them
after_success() { STEP=6 S_OK=\\Z2 L_OK= T_OK= DONE_PARTITIONING=1; }
state() { echo "$STEP <$S_OK> <$L_OK> <$T_OK> ${DONE_PARTITIONING-unset}"; }
LOCKED='3 <\Z1> <\Z1> <\Z1> unset'
changes() { calls | grep -Ev '^(blockdev|block_devices) '; }

# ------------------------------------------------------ records and commands
# The parted calls of the version before the layouts, with 1024 MB of swap. The
# only difference allowed: under UEFI /boot started at 0, which is sector 34 and
# not aligned.
OLD_bios='parted DISK --script mklabel gpt
parted DISK --script mkpart primary fat32 0 1MB
parted DISK --script set 1 bios_grub on
parted DISK --script mkpart primary ext4 1MB 512M
parted DISK --script set 2 boot on
parted DISK --script mkpart primary ext4 512M -1024M
parted DISK --script mkpart primary linux-swap -1024M 100%'
OLD_uefi='parted DISK --script mklabel gpt
parted DISK --script mkpart primary fat32 1MB 512M
parted DISK --script set 1 boot on
parted DISK --script mkpart primary ext4 512M -1024M
parted DISK --script mkpart primary linux-swap -1024M 100%'

# also clears what a former use of the whole disk left at its end
OLD_bios="wipefs -a DIR/sda
$OLD_bios"
OLD_uefi="wipefs -a DIR/sda
$OLD_uefi"

for FW in bios uefi; do
  if [ $FW == bios ]; then
    B=2 BOOT_RECORD=ext4:defaults,noatime,discard:2::-F:yes OLD=$OLD_bios
  else
    B=1 BOOT_RECORD=vfat:defaults,noatime:2::-F32:yes OLD=$OLD_uefi
  fi
  M=$(( B + 1 ))
  P=$DISK$M
  for LAYOUT in standard encrypted lvm encrypted-lvm; do
    W="$LAYOUT/$FW"
    reset $FW
    start $LAYOUT
    eq "$W: status" 0 $?
    PARTS=$(printf 'wipefs -a DIR/sda%s\n' $(seq 1 $M))
    CRYPT="wipefs -a DIR/sda$M
cryptsetup luksFormat -q --type luks2 --key-file=- DIR/sda$M
cryptsetup open --type luks --key-file=- DIR/sda$M crypt0"
    ONE="$(sed '/512M -1024M/,$d' <<< "$OLD")
parted DISK --script mkpart primary ext4 512M 100%"
    R=/dev/lunar/root S=/dev/lunar/swap FILE= PV=DIR/sda$M
    case $LAYOUT in
      standard)
        R=$P S=$DISK$(( M + 1 ))
        WANT="$OLD
partprobe DIR/sda
$PARTS
wipefs -a DIR/sda$(( M + 1 ))"
        ;;
      encrypted)
        R=/dev/mapper/crypt0 S= FILE=/swapfile
        WANT="$ONE
partprobe DIR/sda
$PARTS
$CRYPT"
        ;;
      lvm)
        WANT="$ONE
parted DISK --script set $M lvm on
partprobe DIR/sda
$PARTS"
        ;;
      encrypted-lvm)
        PV=/dev/mapper/crypt0
        WANT="$ONE
partprobe DIR/sda
$PARTS
$CRYPT"
        ;;
    esac
    if [[ $LAYOUT == *lvm ]]; then
      WANT+="
wipefs -a $PV
vgcreate -y lunar $PV
lvcreate -y -W y --devices $PV -L 1024m -n swap lunar
lvcreate -y -W y --devices $PV -L 20g -n root lunar"
      # 8 GB available, so the default takes everything
      WANT=${WANT/-L 20g/-l 100%FREE}
    fi
    eq "$W: commands" "$WANT" "$(changes)"
    RECORDS="$DISK$B:/boot:$BOOT_RECORD
$R:/:ext4:defaults,noatime,discard:1::-F:yes"
    [ -z "$S" ] || RECORDS+="
$S:swap:swap:defaults,discard:0::-f:yes"
    eq "$W: records" "$RECORDS" "$(printf '%s\n' "${PARTITIONS[@]}")"
    eq "$W: state" "$R $DISK$B <$FILE> 1024 <${S:+1}> 6 \\Z2 <> <> 1" \
      "$ROOT $BOOT <$SWAPFILE> $SWAPSIZE <$SWAP_ENABLED> $STEP $S_OK <$L_OK> <$T_OK> $DONE_PARTITIONING"
    eq "$W: rescan knows the records" "block_devices rescan ${#PARTITIONS[@]}" "$(tail -n 1 "$T/calls")"
    eq "$W: no message" "" "$(grep -E '^msgbox|UNEXPECTED' "$T/shown")"
    if [[ $LAYOUT == encrypted* ]]; then
      eq "$W: passphrase" "$PW|"$'\n'"$PW|" "$(cat "$T/stdin")"
    fi
    eq "$W: passphrase in the log or an argument" "" "$(grep -hF "$PW" "$LOG" "$T/calls")"

    # --------------------------------------------- each command failing
    for LINE in $(sort -u "$T/calls" | grep -vE '^(blockdev|block_devices)'); do
      reset $FW
      echo "$LINE" > "$T/fail"
      after_success
      WHY="$W: $LINE fails"
      start $LAYOUT
      eq "$WHY: status" 1 $?
      eq "$WHY: PARTITIONS" 0 ${#PARTITIONS[@]}
      eq "$WHY: state" "$LOCKED" "$(state)"
      eq "$WHY: nothing stays open" "" "$(cat "$T/open")"
      eq "$WHY: one message" 1 "$(grep -c '^msgbox' "$T/shown")"
      eq "$WHY: message" "$(seq 2 9 | sed "s/^/${LINE%% *} error /")" \
        "$(sed -n '/^msgbox/,$p' "$T/shown" | grep ' error ')"
      eq "$WHY: log" "${LINE%% *} error 1" "$(grep -m1 ' error ' "$LOG")"
      # what was made on the last partition is cleared
      if [[ $LINE == *create* ]]; then
        eq "$WHY: cleared" "wipefs -a $P" "$(grep -v ^block_devices "$T/calls" | tail -n 1)"
        eq "$WHY: no group left" "" "$(grep "^$P " "$T/pv")"
      fi
      [[ $LAYOUT != encrypted* ]] || eq "$WHY: passphrase in the log" "" "$(grep -F "$PW" "$LOG")"
    done
  done
done

eq "the locked state is the one at the start" "$(printf '%s_OK="\\\\Z1"\n' L S T)" \
  "$(grep -oE '\b[LST]_OK="\\\\Z1"' "$HERE/../../lunar-install/lib/installer.lunar")"

# --------------------------------- members of a RAID array that isn't started
while IFS='|' read -r what file line want; do
  reset
  [ -z "$file" ] || echo "$line" > "$T/$file"
  echo '/dev/mapper/crypt0 crypt' > "$T/open"
  RAIDARRAYS=( "md0:1:${DISK}2,/dev/sdz1:/dev/mapper/crypt0" ) RAID_GONE=()
  ON_DISK=/dev/mapper/crypt0
  start encrypted
  eq "RAID, $what" "$want" "${RAIDARRAYS[*]}"
  eq "RAID, $what: for the message" "$([[ $want == *crypt0 ]] || echo 2)" "${RAID_GONE[*]:+${#RAID_GONE[@]}}"
  [ "$what" != "done" ] || eq "RAID: the name is free" /dev/mapper/crypt0 "$ROOT"
done << ROWS
done|||md0:1:/dev/sdz1:
the first command fails|fail|wipefs -a $DISK|md0:1:/dev/sdz1:
a later command fails|fail|partprobe $DISK|md0:1:/dev/sdz1:
closing fails|fail|cryptsetup close crypt0|md0:1:${DISK}2,/dev/sdz1:/dev/mapper/crypt0
mounted|mounts|$DISK /mnt|md0:1:${DISK}2,/dev/sdz1:/dev/mapper/crypt0
mounted during the questions|late|mounts $DISK /mnt|md0:1:${DISK}2,/dev/sdz1:/dev/mapper/crypt0
ROWS
reset
answer standard -
express_mkpart "$DISK"
eq "RAID, canceled" "md0:1:${DISK}2,/dev/sdz1:/dev/mapper/crypt0" "${RAIDARRAYS[*]}"
RAIDARRAYS=()

# ------------------------------------------------------------------ cancel
canceled()
{ # DESCRIPTION ANSWERS...
  local before
  before=$(variables)
  answer "${@:2}"
  express_mkpart "$DISK"
  eq "$1: status" 1 $?
  eq "$1: variables" "$before" "$(variables)"
  eq "$1: nothing done" "" "$(changes)"
  eq "$1: answers used" "" "$(cat "$T/answers")"
}
for OLD_PW in '' 'the old one'; do
  for LAYOUT in standard encrypted lvm encrypted-lvm; do
    LINES_ASKED=( $(questions $LAYOUT) )
    for (( N=0 ; N<=${#LINES_ASKED[@]} ; N++ )); do
      reset
      PASSPHRASE=$OLD_PW PASSPHRASE_KEYMAP=${OLD_PW:+de}
      REPLIES=( "${LINES_ASKED[@]:0:N}" - )
      # the menu that offers the old passphrase comes after the layout
      if [ -n "$OLD_PW" ] && [[ $LAYOUT == encrypted* ]] && (( N > 0 )); then
        canceled "$LAYOUT, Cancel at the reuse menu" $LAYOUT -
        reset
        PASSPHRASE=$OLD_PW PASSPHRASE_KEYMAP=de
        REPLIES=( $LAYOUT New "${LINES_ASKED[@]:1:N-1}" - )
      fi
      canceled "$LAYOUT, <$OLD_PW>, Cancel at question $N" "${REPLIES[@]}"
    done
  done
done

for LAYOUT in encrypted lvm encrypted-lvm; do
  reset bios 1024
  canceled "$LAYOUT, too small" $LAYOUT
  eq "$LAYOUT, too small: message" 'msgbox: This disk is too small.' "$(tail -n 1 "$T/shown")"
done
reset
express_mkpart ''; eq "no disk" 1 $?
eq "no disk: nothing done" "" "$(calls)$(cat "$T/shown")"
reset
echo "blockdev --getsize64 $DISK" > "$T/fail"
canceled "unknown size" lvm

# -------------------------------------------------------------------- size
while IFS='|' read -r size option; do
  reset bios 244198
  echo "MemTotal: 8000000 kB" > "$MEMINFO"
  if [ -n "$option" ]; then
    start lvm "$size"
    eq "size <$size>" "lvcreate -y -W y --devices DIR/sda3 $option -n root lunar" "$(changes | tail -n 1)"
  else
    answer lvm "$size" -
    express_mkpart "$DISK"
    eq "size <$size>: message" 'msgbox: Enter a whole number from 1 to 222.' "$(grep ^msgbox "$T/shown")"
    eq "size <$size>: nothing done" "" "$(changes)"
  fi
done << 'ROWS'
=|-L 111g
1|-L 1g
221|-L 221g
222|-l 100%FREE
0|
223|
050|
50.5|
50G|
abc|
|
18446744073709551617|
ROWS
eq "size question" 'inputbox: Size of the root volume|The volume group "lunar" has 222 GB available after swap. Space you don'\''t use now stays free for more volumes, such as /home, or for growing root later.\n\nSize in GB (1-222):' \
  "$(grep -m1 ^inputbox "$T/shown")"
eq "layout menu" "menu [standard]: Disk layout for $DISK|" "$(head -n 1 "$T/shown")"
reset bios 2200
answer lvm yes
express_mkpart "$DISK"; eq "1 GB available: no size question" 0 $?
eq "1 GB available: root" "lvcreate -y -W y --devices DIR/sda3 -l 100%FREE -n root lunar" "$(changes | tail -n 1)"

# ----------------------------------------------------------------- summary
FORGET='\n\nOld data is not overwritten: parts of it can stay readable until new data replaces it.\n\nIf you forget the passphrase, your data cannot be recovered.'
FREE='\n\n111.0 GB stays free in volume group lunar for more volumes (step G).'
summary()
{ # LAYOUT SIZE LINES
  reset "$FW" 244198
  echo "MemTotal: 8000000 kB" > "$MEMINFO"
  answer $(questions "$1" "$2") -
  express_mkpart "$DISK"
  eq "summary of $1, $2" "yesno: Everything on $DISK will be erased.\n\n/boot: 0.5 GB, $3" "$(tail -n 1 "$T/shown")"
}
FW=bios
summary standard '' 'ext4\n/: 223.0 GB, ext4\nswap: 15.0 GB'
summary encrypted '' "ext4\n/: 238.0 GB, ext4, encrypted\n/swapfile: 15.8 GB, swap, encrypted$FORGET"
summary lvm = "ext4\n/: 111.0 GB, ext4\nswap: 15.8 GB$FREE"
summary encrypted-lvm = "ext4\n/: 111.0 GB, ext4, encrypted\nswap: 15.8 GB, encrypted$FREE$FORGET"
summary lvm 222 'ext4\n/: 222.2 GB, ext4\nswap: 15.8 GB'
summary lvm 221 "ext4\n/: 221.0 GB, ext4\nswap: 15.8 GB${FREE/111/1}"
FW=uefi
summary standard '' 'vfat\n/: 223.0 GB, ext4\nswap: 15.0 GB'
for LAYOUT in standard encrypted-lvm; do
  reset
  CONFIRM=off
  answer $(questions $LAYOUT)
  express_mkpart "$DISK"; eq "$LAYOUT, CONFIRM=off" 0 $?
  eq "$LAYOUT, CONFIRM=off: no summary" "" "$(grep -E '^yesno|UNEXPECTED' "$T/shown")"
done

# -------------------------------------------------------------- group name
while IFS='|' read -r what want vg pv md; do
  reset
  echo "${md/DISK/$DISK}" > "$T/arrays"
  : > "${DISK}3"
  tr ' ' '\n' <<< "$vg" > "$T/vg"
  tr ',' '\n' <<< "$pv" | sed "s|DISK|$DISK|" > "$T/pv"
  eq "group name, $what" "$want" "$(express_group_name "$DISK")"
done << 'ROWS'
no group|lunar||
another name|lunar|u1:lunar2:0:0:0:|/dev/sdb1 u1 lunar2
on another disk|lunar1|u1:lunar:0:0:0:|/dev/sdb1 u1 lunar
two on another disk|lunar2|u1:lunar:0:0:0: u2:lunar1:0:0:0:|/dev/sdb1 u1 lunar,/dev/sdb2 u2 lunar1
on this disk only|lunar|u1:lunar:0:0:0:|DISK3 u1 lunar
also on another disk|lunar1|u1:lunar:0:0:0:|DISK3 u1 lunar,/dev/sdb1 u1 lunar
a disk is missing|lunar1|u1:lunar:0:0:1:|DISK3 u1 lunar
two with the name|lunar1|u1:lunar:0:0:0: u2:lunar:0:0:0:|DISK3 u1 lunar,/dev/sdb1 u2 lunar
disks unknown|lunar1|u1:lunar:0:0:0:|
on an array on this disk|lunar|u1:lunar:0:0:0:|/dev/md100 u1 lunar|/dev/md100 DISK
on an array with another disk|lunar1|u1:lunar:0:0:0:|/dev/md100 u1 lunar|/dev/md100 DISK /dev/sdb
on an array on another disk|lunar1|u1:lunar:0:0:0:|/dev/md100 u1 lunar|/dev/md100 /dev/sdb
ROWS

# ------------------------------------------------------------------ waiting
reset
: > "$T/slept"
real_express_wait "$T/log" "$T/missing" 2> "$T/err"; eq "a node that doesn't appear" 1 $?
eq "a node that doesn't appear: message" "$T/missing did not appear." "$(cat "$T/err")"
eq "a node that doesn't appear: gives up" 100 "$(wc -l < "$T/slept" | tr -d ' ')"

# an old group came back and was started on the new partition
reset
echo 2 > "$T/busy"
start lvm; eq "partition in use for a moment" 0 $?
eq "partition in use for a moment: waits" 2 "$(grep -c . "$T/slept")"
eq "partition in use for a moment: retries" 3 "$(grep -c "^wipefs -a ${DISK}1$" "$T/calls")"

reset
echo 99 > "$T/busy"
start lvm; eq "partition that stays in use" 1 $?
eq "partition that stays in use: attempts" 3 "$(grep -c "^wipefs -a ${DISK}1$" "$T/calls")"
eq "partition that stays in use: waits" 2 "$(grep -c . "$T/slept")"

# ---------------------------------------------------- the old partitions
reset
touch "${DISK}1" "${DISK}5"
start lvm; eq "old partitions" 0 $?
eq "old partitions: cleared before the new table" "wipefs -a DIR/sda5
wipefs -a DIR/sda1
wipefs -a DIR/sda
parted DISK --script mklabel gpt" "$(changes | head -n 4)"

reset
touch "${DISK}1" "${DISK}5"
echo "wipefs -a ${DISK}1" > "$T/fail"
after_success
start lvm; eq "old partition can't be cleared" 1 $?
eq "old partition can't be cleared: the table is untouched" "" "$(grep -E "^parted|^wipefs -a $DISK\$" "$T/calls")"
eq "old partition can't be cleared: state" "$LOCKED" "$(state)"

reset
echo "wipefs -a $DISK" > "$T/fail"
start lvm; eq "old signatures of the disk stay" 1 $?
eq "old signatures of the disk stay: the table is untouched" "" "$(grep ^parted "$T/calls")"

# ------------------------------------------------------------ a disk in use
in_use()
{ # WHAT FILE LINE MESSAGE: noticed at the start, or only after Yes
  local before open
  open=$(cat "$T/open")
  echo "$3" >> "$T/$2"
  after_success
  PASSPHRASE='the old one' PASSPHRASE_KEYMAP=de
  before=$(variables)
  express_mkpart "$DISK"; eq "$1: status" 1 $?
  eq "$1: variables" "$before" "$(variables)"
  eq "$1: nothing done" "" "$(calls)"
  eq "$1: only the message" "msgbox: $4" "$(cat "$T/shown")"
  eq "$1: stays open" "$open" "$(cat "$T/open")"

  grep -vxF -- "$3" "$T/$2" > "$T/new"
  mv "$T/new" "$T/$2"
  echo "$2 $3" > "$T/late"
  : > "$T/shown"
  PASSPHRASE= PASSPHRASE_KEYMAP=
  start encrypted-lvm; eq "$1 after Yes: status" 1 $?
  eq "$1 after Yes: nothing done" "" "$(changes)"
  eq "$1 after Yes: PARTITIONS" 0 ${#PARTITIONS[@]}
  eq "$1 after Yes: state" "$LOCKED" "$(state)"
  eq "$1 after Yes: one message" "msgbox: Partitioning $DISK failed:" "$(grep ^msgbox "$T/shown")"
  eq "$1 after Yes: message" "$4" "$(grep -xF -- "$4" "$T/shown")"
  eq "$1 after Yes: stays open" "$open" "$(cat "$T/open")"
}
MOUNTED="$DISK can't be erased: %s is mounted on %s. Unmount it first."
old_disk()
{
  reset
  touch "${DISK}1" "${DISK}2" "${DISK}3"
  printf '%s\n' '/dev/mapper/crypt7 crypt' '/dev/mapper/my--vg-root lvm' > "$T/open"
  echo "${DISK}3 u1 my-vg" > "$T/pv"
}
while IFS='|' read -r what dev points name mnt; do
  old_disk
  dev=${dev/DISK/$DISK} name=${name/DISK/$DISK}
  in_use "$what" mounts "$dev $points" "$(printf "$MOUNTED" "$name" "$mnt")"
done << 'ROWS'
old partition in use|DISK1|/mnt|DISK1|/mnt
the disk itself mounted|DISK|/media|DISK|/media
LUKS device mounted|/dev/mapper/crypt7|/home|/dev/mapper/crypt7|/home
volume mounted|/dev/mapper/my--vg-root|/|/dev/my-vg/root|/
two mount points|DISK2|/mnt\x0a/mnt/a\x20b|DISK2|/mnt/a b
ROWS
old_disk
in_use "partition used as swap" mounts "${DISK}2 [SWAP]" \
  "$DISK can't be erased: ${DISK}2 is used as swap. Turn it off first (swapoff ${DISK}2)."
old_disk
in_use "volume used as swap" mounts "/dev/mapper/my--vg-root [SWAP]" \
  "$DISK can't be erased: /dev/my-vg/root is used as swap. Turn it off first (swapoff /dev/my-vg/root)."

# the one that can be unmounted first
old_disk
printf '%s\n' "${DISK}1 /mnt" "${DISK}2 /mnt/boot" "${DISK}3 /mnt" > "$T/mounts"
canceled "nested mounts"
eq "nested mounts: message" "msgbox: $(printf "$MOUNTED" "${DISK}2" /mnt/boot)" "$(cat "$T/shown")"

# its group can't be closed either
old_disk
echo /dev/my-vg/home > "$T/elsewhere"
in_use "volume on another disk of the group" mounts "/dev/mapper/my--vg-home /home" \
  "$(printf "$MOUNTED" /dev/my-vg/home /home)"

old_disk
: > "$T/no_lsblk"
canceled "devices unknown"
eq "devices unknown: message" "msgbox: The devices on $DISK could not be read. The full output is in $LOG." "$(cat "$T/shown")"
rm "$T/no_lsblk"

# ------------------------------------------------------------ RAID arrays
NAMED="$DISK is used by RAID array md100. Stop it in a shell first (mdadm --stop /dev/md100)."
for LAYOUT in standard encrypted lvm encrypted-lvm; do
  reset
  echo "/dev/md100 $DISK" > "$T/old_md"
  start $LAYOUT; eq "$LAYOUT, old array comes back" 0 $?
  eq "$LAYOUT, old array comes back: stopped" 1 "$(grep -cx 'mdadm --stop /dev/md100' "$T/calls")"

  reset
  echo "/dev/md100 $DISK /dev/sdb" > "$T/old_md"
  start $LAYOUT; eq "$LAYOUT, old array with another disk" 1 $?
  eq "$LAYOUT, old array with another disk: not stopped" "" "$(grep ^mdadm "$T/calls")"
  eq "$LAYOUT, old array with another disk: named" "$NAMED" "$(grep -xF "$NAMED" "$T/shown")"
done

# there before the run, on this disk only or not
for OTHER in '' ' /dev/sdb'; do
  old_disk
  in_use "array of the user$OTHER" arrays "/dev/md100 $DISK$OTHER" "$NAMED"
done

# another command fails while the old array is there: it is gone afterwards
reset
echo "/dev/md100 $DISK" > "$T/old_md"
echo "partprobe $DISK" > "$T/fail"
start lvm; eq "failure with an old array" 1 $?
eq "failure with an old array: stopped" "" "$(cat "$T/arrays")"

# an array on other disks is nobody's business
reset
echo "/dev/md100 /dev/sdb" > "$T/arrays"
start lvm; eq "array on another disk" 0 $?
eq "array on another disk: not stopped" "" "$(grep ^mdadm "$T/calls")"

[ $FAILED == 0 ] && echo PASS
exit $FAILED
