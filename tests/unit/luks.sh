#!/usr/bin/env bash
# Unit tests of the encryption screen: bash tests/unit/luks.sh
# (luks.lunar on storage.lunar and block_devices.lunar). No root and no
# devices: the storage commands are functions that log their arguments to
# $T/calls and work on a model in $T; the dialogs are answered from $T/script.

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 1
T=$(mktemp -d) && [ -d "$T" ] || exit 1
trap 'rm -rf "${T:?}"' EXIT
export IFS=$'\t\n'
unset LC_ALL PASSPHRASE PASSPHRASE_KEYMAP KEYMAP
FAILED=0
MDSTAT=$T/mdstat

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
# tree:    "PARENT NAME TYPE" lines, NAME sits on PARENT, "-" for a disk
# blkid:   "NAME TYPE" lines, what blkid -p finds
# mb:      "DEV MB" lines, sizes other than 100 MB
# pv:      "DEV UUID NAME" lines, UUID and NAME of the group on DEV
# lv:      active volumes of complete groups
# pass:    "DEV PASSPHRASE" lines
# fail:    a command line starting with this text fails with 12 lines
# script:  the answers to the dialogs, one per line
# dialogs: "KIND: TEXT" of each dialog, then what was answered
reset()
{
  local f
  for f in calls tree blkid mb pv lv pass fail script dialogs flags items log; do : > "$T/$f"; done
  LOG=$T/log
  CONFIRM=on
  unset DEVICES PROC_PARTITIONS_MD5 PASSPHRASE PASSPHRASE_KEYMAP KEYMAP
  PARTITIONS=()
  RAIDARRAYS=()
}

called()
{
  local IFS=' ' n
  echo "$*" >> "$T/calls"
  if [ -s "$T/fail" ] && [[ "$*" == "$(< "$T/fail")"* ]]; then
    for n in 01 02 03 04 05 06 07 08 09 10 11 12; do echo "output $n" >&2; done
    return 1
  fi
}

# log the arguments of the ordinary commands too
for c in awk cat cut grep head sed sort tail tr; do
  eval "$c() { echo \"$c \$*\" >> \"\$T/calls\"; command $c \"\$@\"; }"
done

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

# The number of a device under any name: 253:N is /dev/dm-N, the Nth
# device-mapper node of the tree. A link in $T counts as what it points to.
stat()
{
  local path=$3
  [ "$1 $2" = "-Lc %Hr:%Lr" ] || { echo "unexpected stat $*" >&2; return 9; }
  [ ! -L "$path" ] || path=$(readlink "$path")
  command awk -v n="$(node_of "$path")" '
    seen[$2]++ { next }
    { number = $2 ~ "^/dev/mapper/" ? "253:" dm++ : "8:" NR }
    $2 == n || (number ~ /^253:/ && n == "/dev/dm-" substr(number, 5)) { print number; ok = 1; exit }
    END { exit !ok }' "$T/tree"
}

walk()
{ # up|down NODE
  local p n t
  command awk -v n="$2" '$2 == n { print $2, $3; exit }' "$T/tree"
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
  [[ $1 != *s* ]] || dir=down
  if [ -n "$3" ]; then
    dev=$(node_of "$3")
    command grep -qF -- " $dev " "$T/tree" || { echo "lsblk: $3: not a block device" >&2; return 32; }
  fi
  for dev in ${dev:-$(command awk '$1 == "-" { print $2 }' "$T/tree")}; do
    walk $dir "$dev"
  done | case $2 in
    NAME,TYPE) command cat ;;
    FSTYPE) command sed 's/.*//' ;;
    *) echo "unexpected column $2" >&2 ;;
  esac
}

blkid()
{
  called blkid "$@"
  command awk -v d="$(node_of "${*: -1}")" '$1 == d { print $2; ok = 1 } END { exit ok ? 0 : 2 }' "$T/blkid"
}

blockdev()
{
  called blockdev "$@"
  [ "$1" = --getsize64 ] || return 9
  command awk -v d="$2" '$1 == d { mb = $2 } END { printf "%d\n", (mb ? mb : 100) * 1048576 }' "$T/mb"
}

pvs()
{
  local f=2
  called pvs "$@"
  [[ $* != *vg_name* ]] || f=3
  command awk -v d="${*: -1}" -v f=$f '$1 == d { print "  " $f; ok = 1 } END { exit !ok }' "$T/pv"
}

lvs() { called lvs "$@"; command sed 's/^/  /' "$T/lv"; }
vgs() { called vgs "$@"; echo "  0"; }
vgchange() { called vgchange "$@"; }
udevadm() { return 1; }
md5sum() { echo same; }
dmsetup() { command grep -qF " /dev/mapper/$2 " "$T/tree"; }

set_type()
{ # DEV [TYPE]
  command awk -v d="$(node_of "$1")" '$1 != d' "$T/blkid" > "$T/new"
  [ -z "$2" ] || echo "$(node_of "$1") $2" >> "$T/new"
  mv "$T/new" "$T/blkid"
}

# -n only reads: the types in $T/signatures, or what blkid says
wipefs()
{
  if [ "$1" = -n ]; then
    cat "$T/signatures" 2> /dev/null || blkid "${*: -1}"
    return 0
  fi
  called wipefs "$@" && set_type "$2"
}

cryptsetup()
{
  local key dev=${*: -1}
  case $1 in
    luksFormat)
      IFS= read -r -d '' key
      called cryptsetup "$@" || return
      set_type "$dev" crypto_LUKS
      command grep -v "^$dev " "$T/pass" > "$T/new"
      echo "$dev $key" >> "$T/new"
      mv "$T/new" "$T/pass" ;;
    open)
      IFS= read -r -d '' key
      dev=${*: -2:1}
      called cryptsetup "$@" || return
      [ -n "$key" ] || { echo "Nothing to read on input." >&2; return 1; }
      command grep -qxF -- "$dev $key" "$T/pass" || { echo "No key available with this passphrase." >&2; return 2; }
      echo "$(node_of "$dev") /dev/mapper/${*: -1} crypt" >> "$T/tree" ;;
    close)
      called cryptsetup "$@" || return
      command awk -v n="/dev/mapper/$2" '$2 != n' "$T/tree" > "$T/new"
      mv "$T/new" "$T/tree" ;;
    status)
      called cryptsetup "$@"
      command awk -v n="/dev/mapper/$2" '$2 == n { print "  device:  " $1 }' "$T/tree" ;;
    erase) called cryptsetup "$@" ;;
    isLuks) [ ! -e "$T/damaged" ] && command grep -qxF "$(node_of "$dev") crypto_LUKS" "$T/blkid" ;;
    *) return 9 ;;
  esac
}

# answers: yes, no, default, cancel, a menu tag, or "=TEXT" for a passphrase
fake_dialog()
{
  local flags='' title='' kind text answer items=()
  while [ $# -gt 0 ]; do
    case $1 in
      --msgbox|--yesno|--menu|--passwordbox) kind=${1#--} text=$2; shift 2; break ;;
      --title) title="$2 | "; shift ;;
      --cancel-label|--default-item) flags+=" $1=$2"; shift ;;
      *) flags+=" $1" ;;
    esac
    shift
  done
  text=${text//'\n'/ }
  text=${text//$'\n'/ }
  while [[ $text == *'  '* ]]; do text=${text//'  '/ }; done
  # the text of a titled menu is free
  [ -z "$title" ] || text=
  echo "$kind: $title$text" >> "$T/dialogs"
  echo "$kind$flags" >> "$T/flags"
  if [ "$kind" = menu ]; then
    shift 3
    : > "$T/items"
    while [ $# -gt 1 ]; do
      items+=( "$1" )
      echo "$1 = $2" >> "$T/items"
      shift 2
    done
  fi
  [ "$kind" != msgbox ] || return 0
  IFS= read -r answer < "$T/script"
  command sed 1d "$T/script" > "$T/script.new"
  mv "$T/script.new" "$T/script"
  case $kind:$answer in
    *:) echo "UNEXPECTED" >> "$T/dialogs"; return 1 ;;
    *:cancel) return 1 ;;
    yesno:yes) return 0 ;;
    yesno:no) return 1 ;;
    yesno:default) [[ $flags != *--defaultno* ]] ;;
    passwordbox:=*) printf %s "${answer#=}" ;;
    menu:default) printf %s "${flags##*--default-item=}" ;;
    menu:*)
      [[ $'\n'"${items[*]/%/$'\n'}" == *"$answer"$'\n'* ]] || echo "NOT OFFERED: $answer" >> "$T/dialogs"
      printf %s "$answer" ;;
    *) echo "UNEXPECTED ANSWER $answer" >> "$T/dialogs"; return 1 ;;
  esac
}
DIALOG=$'fake_dialog\n--stdout'

script() { printf '%s\n' "$@" > "$T/script"; : > "$T/dialogs"; : > "$T/flags"; : > "$T/calls"; }
asked()
{ # DESCRIPTION DIALOG...: exactly these were shown, and all answers used
  local what=$1 IFS=$'\n'
  shift
  eq "$what: dialogs" "$*" "$(< "$T/dialogs")"
  eq "$what: unused answers" "" "$(< "$T/script")"
}
changes() { command grep -E '^(wipefs|cryptsetup (luksFormat|open|close|erase))' "$T/calls"; }
no_secret()
{ # DESCRIPTION TEXT
  ! command grep -qF -- "$2" "$T/calls" || eq "$1: passphrase in the arguments" "" "$2"
  ! command grep -qF -- "$2" "$T/log" || eq "$1: passphrase in the log" "" "$2"
}

Y='menu: Encrypt a partition or volume | '
PW1='passwordbox: Passphrase for the encryption (at least 8 characters):'
PW2='passwordbox: Enter the passphrase again:'
FORGET='Old data is not overwritten: parts of it can stay readable until new data replaces it. If you forget the passphrase, your data cannot be recovered.'
SHORT='msgbox: Use at least 8 characters.'
CHARS='msgbox: Use only unaccented letters, digits, spaces and symbols.'
MISMATCH='msgbox: Passphrases did not match, please enter them again.'
WRONG='msgbox: Wrong passphrase, try again.'
NOTHING='msgbox: There is nothing to encrypt. Create a partition first (step P).'

# ---------------------------------------------------------- ask_passphrase
reset
KEYMAP=us
script '=short' '=lösenord1' =lunar123 =lunar124 '= My pass 1 ' '= My pass 1 '
ask_passphrase; eq "passphrase loop: status" 0 $?
asked "passphrase loop" "$PW1" "$SHORT" "$PW1" "$CHARS" "$PW1" "$PW2" "$MISMATCH" "$PW1" "$PW2"
eq "passphrase loop: result" ' My pass 1 ' "$PASSPHRASE"
eq "passphrase loop: keymap" us "$PASSPHRASE_KEYMAP"
eq "passphrase loop: always --insecure" "" "$(command grep passwordbox "$T/flags" | command grep -v -- --insecure)"

REUSE='menu: '
KEYMAP=sv-latin1
script default
ask_passphrase; eq "same: status" 0 $?
eq "same: asked once" 1 "$(command wc -l < "$T/dialogs" | command tr -d ' ')"
eq "same: items" $'Same = Use the same passphrase as before\nNew = Enter a new passphrase' "$(< "$T/items")"
eq "same: default" "menu --stdout --default-item=Same" "$(< "$T/flags")"
eq "same: result" ' My pass 1 ' "$PASSPHRASE"
eq "same: keymap" us "$PASSPHRASE_KEYMAP"
for answers in cancel $'New\ncancel' $'New\n=lunar123\ncancel'; do
  script $answers
  ask_passphrase; eq "cancel [$answers]: status" 1 $?
  eq "cancel [$answers]: the old one is kept" ' My pass 1 /us' "$PASSPHRASE/$PASSPHRASE_KEYMAP"
done
unset KEYMAP
script New =other-pass9 =other-pass9
ask_passphrase; eq "new: status" 0 $?
eq "new: result, keymap unset" other-pass9/ "$PASSPHRASE/$PASSPHRASE_KEYMAP"
unset PASSPHRASE
script cancel
ask_passphrase; eq "first cancel: status" 1 $?
eq "first cancel: no passphrase" "" "$PASSPHRASE"
# unlocked an old device with it, but too short for a new one
PASSPHRASE=short
script '=lunar123' '=lunar123'
ask_passphrase
asked "a stored one that breaks the rules" "$PW1" "$PW2"

# ----------------------------------------------------------------- listing
# sda1: BIOS boot; sda2: empty; sda3: assigned; sda4: group lunar with v1, v2
# (locked) and v3 (open as crypt2); sda5: locked; sda6: open, group data on
# it; sda7: open, assigned; sda8, sda9: a pending array; sda10: extended;
# sdb: LUKS on the disk; sdc: md0, and md1 with partitions
listing_model()
{
  reset
  command cat > "$T/tree" << 'TREE'
- /dev/sda disk
/dev/sda /dev/sda1 part
/dev/sda /dev/sda2 part
/dev/sda /dev/sda3 part
/dev/sda /dev/sda4 part
/dev/sda4 /dev/mapper/lunar-v1 lvm
/dev/sda4 /dev/mapper/lunar-v2 lvm
/dev/sda4 /dev/mapper/lunar-v3 lvm
/dev/mapper/lunar-v3 /dev/mapper/crypt2 crypt
/dev/sda /dev/sda5 part
/dev/sda /dev/sda6 part
/dev/sda6 /dev/mapper/crypt0 crypt
/dev/mapper/crypt0 /dev/mapper/data-d1 lvm
/dev/mapper/crypt0 /dev/mapper/data-d2 lvm
/dev/sda /dev/sda7 part
/dev/sda7 /dev/mapper/crypt1 crypt
/dev/sda /dev/sda8 part
/dev/sda /dev/sda9 part
/dev/sda /dev/sda10 part
- /dev/sdb disk
/dev/sdb /dev/mapper/crypt3 crypt
- /dev/sdc disk
/dev/sdc /dev/sdc1 part
/dev/sdc1 /dev/md0 raid1
/dev/sdc /dev/sdc2 part
/dev/sdc2 /dev/md1 raid1
/dev/md1 /dev/md1p1 part
/dev/md1 /dev/md1p2 part
TREE
  printf '%s\n' '/dev/sda3 ext4' '/dev/sda4 LVM2_member' '/dev/mapper/lunar-v2 crypto_LUKS' \
    '/dev/mapper/lunar-v3 crypto_LUKS' '/dev/sda5 crypto_LUKS' '/dev/sda6 crypto_LUKS' \
    '/dev/mapper/crypt0 LVM2_member' '/dev/mapper/data-d2 crypto_LUKS' '/dev/sda7 crypto_LUKS' \
    '/dev/sda9 crypto_LUKS' '/dev/sdb crypto_LUKS' '/dev/sdc1 linux_raid_member' \
    '/dev/sdc2 linux_raid_member' > "$T/blkid"
  printf '%s\n' '/dev/sda1 1' '/dev/sda5 31' '/dev/sda10 0.001' '/dev/lunar/v1 32' \
    '/dev/sda2 2048' > "$T/mb"
  printf '%s\n' /dev/lunar/v1 /dev/lunar/v2 /dev/lunar/v3 /dev/data/d1 /dev/data/d2 > "$T/lv"
  printf '%s\n' '/dev/sda4 uuid-1 lunar' '/dev/mapper/crypt0 uuid-2 data' > "$T/pv"
  PARTITIONS=( "/dev/sda3:/:ext4:defaults:1::-F:yes" "/dev/mapper/crypt1:/home:ext4:defaults:2::-F:yes"
    "/dev/md1p1:/srv:ext4:defaults:2::-F:yes" )
  RAIDARRAYS=( "md9:1:/dev/sda8:/dev/sda9" )
  block_devices rescan
}
listing_model
script cancel
luks_setup; eq "listing: status" 0 $?
asked "listing" "$Y"
eq "listing: cancel label" "menu --stdout --cancel-label=Done" "$(< "$T/flags")"
eq "listing" "$(LC_ALL=C command sort << 'WANT'
/dev/sda2 = 2.0 GB, not encrypted: encrypt it
/dev/sda6 = 100 MB, encrypted, open (crypt0)
/dev/sda7 = 100 MB, encrypted, open (crypt1)
/dev/lunar/v1 = 32 MB, not encrypted: encrypt it
/dev/lunar/v2 = 100 MB, encrypted, locked: unlock it
/dev/lunar/v3 = 100 MB, encrypted, open (crypt2)
/dev/md0 = 100 MB, not encrypted: encrypt it
/dev/md1p2 = 100 MB, not encrypted: encrypt it
WANT
)" "$(LC_ALL=C command sort "$T/items")"
echo '/dev/sda5 32' >> "$T/mb"
script cancel
luks_setup
eq "listing: 32 MB is enough" 1 "$(command grep -c '^/dev/sda5 = 32 MB, encrypted, locked: unlock it$' "$T/items")"
PARTITIONS+=( "/dev/sda5:/srv:ext4:defaults:2::-F:yes" )
script cancel
luks_setup
eq "listing: assigned locked device" "" "$(command grep '^/dev/sda5 ' "$T/items")"

entries()
{ # DEV...: what Y lists of these
  local want
  want=$(IFS='|'; echo "$*")
  script cancel
  luks_setup
  command grep -E "^($want) = " "$T/items"
}
# md1 is like a disk: only its partitions are listed, whatever they hold
listing_model
PARTITIONS=()
printf '%s\n' '/dev/md1p1 ext4' '/dev/md1p2 crypto_LUKS' >> "$T/blkid"
block_devices rescan
eq "partitioned array: data and locked" \
  $'/dev/md1p1 = 100 MB, not encrypted: encrypt it\n/dev/md1p2 = 100 MB, encrypted, locked: unlock it' \
  "$(entries /dev/md1 /dev/md1p1 /dev/md1p2)"
echo '/dev/md1p2 /dev/mapper/crypt7 crypt' >> "$T/tree"
eq "partitioned array: open" $'/dev/md1p2 = 100 MB, encrypted, open (crypt7)' \
  "$(entries /dev/md1 /dev/md1p2)"
# a name that ends in a letter has partitions without the "p"
command sed 's/md1/md_home/g; s/md_homep/md_home/g' "$T/tree" > "$T/new"
mv "$T/new" "$T/tree"
block_devices rescan
eq "partitioned array: named" $'/dev/md_home1 = 100 MB, not encrypted: encrypt it' \
  "$(entries /dev/md_home /dev/md_home1)"

listing_model
PARTITIONS=( "/dev/sda2::ext4:defaults:2::-F:yes" )
echo '/dev/sda5 100' >> "$T/mb"
PARTITIONS+=( "/dev/sda5:::::::" )
block_devices rescan
eq "selected without a mount point" "" "$(entries /dev/sda2 /dev/sda5)"

# a whole disk in an array that isn't started
listing_model
printf '%s\n' '- /dev/sdd disk' '/dev/sdd /dev/sdd1 part' '/dev/sdd /dev/sdd2 part' \
  '/dev/sdd /dev/sdd3 part' '/dev/sdd3 /dev/mapper/crypt8 crypt' '- /dev/sddx disk' \
  '/dev/sddx /dev/sddx1 part' >> "$T/tree"
printf '%s\n' '/dev/sdd2 crypto_LUKS' '/dev/sdd3 crypto_LUKS' >> "$T/blkid"
for record in md8:1:/dev/sdd: md8:1:/dev/sde,/dev/sdd: md8:1:/dev/sde:/dev/sdd; do
  RAIDARRAYS=( "$record" )
  block_devices rescan
  eq "disk in a pending array [$record]" \
    $'/dev/sdd3 = 100 MB, encrypted, open (crypt8)\n/dev/sddx1 = 100 MB, not encrypted: encrypt it' \
    "$(entries /dev/sdd1 /dev/sdd2 /dev/sdd3 /dev/sddx1)"
done
# the record of a started array stays
RAIDARRAYS=( md0:1:/dev/sdc1: )
block_devices rescan
eq "started array" $'/dev/md0 = 100 MB, not encrypted: encrypt it' "$(entries /dev/md0 /dev/sdc1)"

# LUKS on LUKS: d1 and the locked d2 are hidden, an open one is not
listing_model
echo '/dev/mapper/data-d2 /dev/mapper/crypt9 crypt' >> "$T/tree"
eq "open on top of LUKS" $'/dev/data/d2 = 100 MB, encrypted, open (crypt9)' \
  "$(entries /dev/data/d1 /dev/data/d2)"
script /dev/data/d2 Close cancel
luks_setup
eq "open on top of LUKS: close" 'cryptsetup close crypt9' "$(changes)"
listing_model
echo '/dev/sda7 20' >> "$T/mb"
eq "small open device" $'/dev/sda7 = 20 MB, encrypted, open (crypt1)' "$(entries /dev/sda7)"

reset
printf '%s\n' '- /dev/sda disk' '/dev/sda /dev/sda1 part' > "$T/tree"
echo '/dev/sda1 1' > "$T/mb"
block_devices rescan
script
: > "$T/script"
luks_setup; eq "nothing to list: status" 0 $?
asked "nothing to list" "$NOTHING"

# -------------------------------------------------------------- encrypting
one_disk()
{ # [TYPE of sda1]
  reset
  printf '%s\n' '- /dev/sda disk' '/dev/sda /dev/sda1 part' '/dev/sda /dev/sda2 part' > "$T/tree"
  [ -z "$1" ] || echo "/dev/sda1 $1" > "$T/blkid"
  block_devices rescan
}
EMPTYQ="yesno: Encrypting erases everything on /dev/sda1. Continue? $FORGET"
SELECT='Select it in step M, or add it to a volume group in step G.'
one_disk
KEYMAP=us
script /dev/sda1 yes =lunar123 =lunar123 /dev/sda2 yes Same cancel
luks_setup
asked "encrypting two" "$Y" "$EMPTYQ" "$PW1" "$PW2" \
  "msgbox: /dev/sda1 is encrypted and open as /dev/mapper/crypt0. $SELECT" \
  "$Y" "${EMPTYQ/sda1/sda2}" "$(command grep 'menu: [^E]' "$T/dialogs")" \
  "msgbox: /dev/sda2 is encrypted and open as /dev/mapper/crypt1. $SELECT" "$Y"
eq "encrypting two: passphrases" $'/dev/sda1 lunar123\n/dev/sda2 lunar123' "$(< "$T/pass")"
eq "encrypting two: device list" $'/dev/mapper/crypt0\n/dev/mapper/crypt1' "$(block_devices list other)"
eq "encrypting two: keymap" us "$PASSPHRASE_KEYMAP"
no_secret "encrypting two" lunar123

for type in ext2 ext3 ext4 xfs btrfs vfat swap ntfs apfs; do
  for CONFIRM in on off; do
    one_disk $type
    case $type in ext[234]|xfs) article=an ;; *) article=a ;; esac
    script /dev/sda1 default cancel
    luks_setup
    asked "$type, CONFIRM=$CONFIRM" "$Y" \
      "yesno: /dev/sda1 contains $article $type filesystem. Encrypting erases everything on it. Continue? $FORGET" "$Y"
    eq "$type, CONFIRM=$CONFIRM: nothing changed" "" "$(changes)"
  done
done

for answers in $'cancel' $'=lunar123\ncancel'; do
  one_disk
  script /dev/sda1 yes $answers cancel
  luks_setup
  eq "cancel at the passphrase [$answers]" "" "$(changes)"
  eq "cancel at the passphrase [$answers]: answers used" "" "$(< "$T/script")"
done

# failures: the last 8 lines, everything in the log
TAIL='output 05 output 06 output 07 output 08 output 09 output 10 output 11 output 12'
for command in 'cryptsetup luksFormat' 'cryptsetup open' wipefs; do
  one_disk
  echo 'an earlier line' > "$T/log"
  echo "$command" > "$T/fail"
  script /dev/sda1 yes =lunar123 =lunar123 cancel
  luks_setup
  asked "$command fails" "$Y" "$EMPTYQ" "$PW1" "$PW2" \
    "msgbox: Encrypting /dev/sda1 failed: $TAIL The full output is in $LOG." "$Y"
  eq "$command fails: log" $'an earlier line\noutput 01' "$(command grep -E 'earlier|output 01' "$T/log")"
  eq "$command fails: nothing open" "" "$(command grep crypt "$T/tree")"
  no_secret "$command fails" lunar123
done

# --------------------------------------------------------- locked devices
locked()
{
  one_disk crypto_LUKS
  echo '/dev/sda2 crypto_LUKS' >> "$T/blkid"
  printf '%s\n' '/dev/sda1 oldpass' "/dev/sda2 ${1:-oldpass}" > "$T/pass"
}
ASK='passwordbox: Passphrase for /dev/sda1:'
not_y() { command grep '^menu: [^E]' "$T/dialogs" | command head -n 1; }
locked
KEYMAP=us
# an empty passphrase is a wrong one, cryptsetup only says so differently
script /dev/sda1 Unlock =wrong = =oldpass /dev/sda2 Unlock cancel
luks_setup
asked "unlocking two" "$Y" "$(not_y)" "$ASK" "$WRONG" "$ASK" "$WRONG" "$ASK" \
  "msgbox: /dev/sda1 is open as /dev/mapper/crypt0." "$Y" "$(not_y | command sed s/sda1/sda2/)" \
  "msgbox: /dev/sda2 is open as /dev/mapper/crypt1." "$Y"
eq "unlocking two: for reuse" oldpass/us "$PASSPHRASE/$PASSPHRASE_KEYMAP"
eq "unlocking two: nothing erased" "" "$(changes | command grep -v 'cryptsetup open')"
eq "unlocking two: device list" $'/dev/mapper/crypt0\n/dev/mapper/crypt1' "$(block_devices list other)"
no_secret "unlocking two" oldpass

locked other-pass
PASSPHRASE=oldpass PASSPHRASE_KEYMAP=us KEYMAP=de
script /dev/sda2 Unlock cancel /dev/sda2 Unlock =other-pass cancel
luks_setup
eq "a stored one that doesn't fit: no message" "" "$(command grep Wrong "$T/dialogs")"
eq "a stored one that doesn't fit: asked" 2 "$(command grep -c 'Passphrase for /dev/sda2:' "$T/dialogs")"
eq "a stored one that doesn't fit: the new one is kept" other-pass/de "$PASSPHRASE/$PASSPHRASE_KEYMAP"

locked
PASSPHRASE=oldpass PASSPHRASE_KEYMAP=us KEYMAP=de
script /dev/sda1 Unlock cancel
luks_setup
eq "opened with the stored one: its keymap" us "$PASSPHRASE_KEYMAP"

for PASSPHRASE in '' oldpass; do
  stored=$PASSPHRASE
  locked
  PASSPHRASE=$stored
  echo 'cryptsetup open' > "$T/fail"
  if [ -n "$stored" ]; then script /dev/sda1 Unlock cancel; else script /dev/sda1 Unlock =oldpass cancel; fi
  luks_setup
  eq "unlocking fails [$stored]" "msgbox: Opening /dev/sda1 failed: $TAIL The full output is in $LOG." \
    "$(command grep msgbox "$T/dialogs")"
  eq "unlocking fails [$stored]: answers used" "" "$(< "$T/script")"
done

locked
script /dev/sda1 cancel /dev/sda1 Encrypt default cancel
luks_setup
eq "locked: items" 'yesno: /dev/sda1 is encrypted. Encrypting it again erases everything on it. Continue? '"$FORGET" \
  "$(command grep yesno "$T/dialogs")"
eq "locked: nothing changed" "" "$(changes)"
script /dev/sda1 Encrypt yes =lunar123 =lunar123 cancel
luks_setup
eq "encrypted again" '/dev/sda1 lunar123' "$(command grep sda1 "$T/pass")"
locked
script /dev/sda1 cancel
menu=$(luks_locked_menu /dev/sda1 > /dev/null; command cat "$T/items")
eq "locked: menu" $'Unlock = Enter the passphrase and keep the data\nEncrypt = Encrypt it again and erase the data\nErase = Remove the encryption and all data' "$menu"

# ------------------------------------------------------ special characters
printf '%s\n' '-leading-dash' '--key-file=/x' '%s%d%n 100%' 'back\slash\n\\' "it's \"quoted\"" \
  '$HOME ${PATH}' '`id` $(id)' '* ? [a-z]*' '  outer spaces  ' '        ' 'a:b;c|d&e<f>#g!' > "$T/special"
while IFS= read -r -u 3 text; do
  one_disk
  script /dev/sda1 yes "=$text" "=$text" /dev/sda1 Close /dev/sda1 Unlock cancel
  luks_setup
  eq "special [$text]: encrypted with it" "/dev/sda1 $text" "$(< "$T/pass")"
  eq "special [$text]: no newline" 1 "$(( $(command wc -l < "$T/pass") ))"
  eq "special [$text]: opened again" 1 "$(command grep -c '/dev/sda1 is open as' "$T/dialogs")"
  eq "special [$text]: answers used" "" "$(< "$T/script")"
  [ -z "${text// /}" ] || no_secret "special [$text]" "$text"
done 3< "$T/special"
# another system can have set one that isn't allowed for a new device
echo 'lösenord ñ 密码' >> "$T/special"
while IFS= read -r -u 3 text; do
  locked "$text"
  script /dev/sda2 Unlock =wrong "=$text" cancel
  luks_setup
  eq "special unlock [$text]" 1 "$(command grep -c '/dev/sda2 is open as' "$T/dialogs")"
  eq "special unlock [$text]: for reuse" "$text" "$PASSPHRASE"
  eq "special unlock [$text]: answers used" "" "$(< "$T/script")"
  [ -z "${text// /}" ] || no_secret "special unlock [$text]" "$text"
done 3< "$T/special"

# content that blkid doesn't name, or as LUKS that is only a leftover and no
# longer opens; "locked" is still up to blkid
: > "$T/damaged"
for CASE in ':vfat ext4:vfat filesystem' 'crypto_LUKS:crypto_LUKS ext4:ext4 filesystem'; do
  IFS=: read -r TYPE SIGNATURES WHAT <<< "$CASE"
  one_disk "$TYPE"
  tr ' ' '\n' <<< "$SIGNATURES" > "$T/signatures"
  if [ -n "$TYPE" ]; then script /dev/sda1 Encrypt no cancel; else script /dev/sda1 no cancel; fi
  luks_setup
  ARTICLE=a; [[ $WHAT != ext4* ]] || ARTICLE=an
  eq "signatures $SIGNATURES" "yesno: /dev/sda1 contains $ARTICLE $WHAT. Encrypting erases everything on it. Continue? $FORGET" \
    "$(command grep yesno "$T/dialogs")"
  eq "signatures $SIGNATURES: nothing changed" "" "$(changes)"
done
rm -f "$T/damaged"
# LUKS that opens, with a leftover of an old filesystem
one_disk crypto_LUKS
printf 'crypto_LUKS\next4\n' > "$T/signatures"
script /dev/sda1 Encrypt no cancel
luks_setup
eq "LUKS with a leftover signature" 'yesno: /dev/sda1 is encrypted. Encrypting it again erases everything on it. Continue? '"$FORGET" \
  "$(command grep yesno "$T/dialogs")"
rm -f "$T/signatures"

# ----------------------------------------------------------- open devices
opened()
{
  one_disk crypto_LUKS
  echo '/dev/sda1 /dev/mapper/crypt0 crypt' >> "$T/tree"
  block_devices rescan
}
ERASEQ='yesno: Erasing removes the encryption and all data on /dev/sda1. Continue?'
opened
script /dev/sda1 Close cancel
luks_setup
eq "close" 'cryptsetup close crypt0' "$(changes)"
eq "close: listed as locked" 1 "$(command grep -c 'sda1 = .*locked: unlock it' "$T/items")"
eq "close: device list" "" "$(block_devices list other)"
for CONFIRM in on off; do
  confirm=$CONFIRM
  opened
  CONFIRM=$confirm
  script /dev/sda1 Erase default cancel
  luks_setup
  eq "erase, No: question" "$ERASEQ" "$(command grep yesno "$T/dialogs")"
  eq "erase, No: nothing changed" "" "$(changes)"
done
opened
script /dev/sda1 Erase yes cancel
luks_setup
eq "erase" $'cryptsetup close crypt0\ncryptsetup erase -q /dev/sda1\nwipefs -a /dev/sda1' "$(changes)"
eq "erase: listed as not encrypted" 1 "$(command grep -c 'sda1 = .*, not encrypted: encrypt it' "$T/items")"
eq "erase: device list" $'/dev/sda1\n/dev/sda2' "$(block_devices list part)"
opened
echo 'cryptsetup close' > "$T/fail"
script /dev/sda1 Close /dev/sda1 Erase yes cancel
luks_setup
eq "close and erase fail" \
  "msgbox: Closing crypt0 failed: $TAIL The full output is in $LOG."$'\n'"msgbox: Erasing /dev/sda1 failed: $TAIL The full output is in $LOG." \
  "$(command grep msgbox "$T/dialogs")"

refused()
{ # DESCRIPTION MESSAGE
  script /dev/sda1 Close /dev/sda1 Erase cancel
  luks_setup
  eq "$1: refused" "msgbox: $2"$'\n'"msgbox: $2" "$(command grep -E 'msgbox|yesno' "$T/dialogs")"
  eq "$1: nothing changed" "" "$(changes)"
}
opened
echo '/dev/mapper/crypt0 uuid-1 my-vg' > "$T/pv"
echo '/dev/mapper/crypt0 /dev/mapper/my--vg-my--lv lvm' >> "$T/tree"
refused "group" 'crypt0 is used by volume group my-vg. Remove it there first.'
PARTITIONS=( "/dev/my-vg/my-lv:/:ext4:defaults:1::-F:yes" )
refused "group with a selected volume" 'crypt0 is used by volume group my-vg. Remove it there first.'
: > "$T/pv"
refused "selected volume, unknown group" 'crypt0 is selected in step M (/). Unassign it there first.'
opened
PARTITIONS=( "/dev/mapper/crypt00:/:ext4:defaults:1::-F:yes" "/dev/mapper/crypt0:/home:ext4:defaults:2::-F:yes" )
refused "selected" 'crypt0 is selected in step M (/home). Unassign it there first.'
opened
PARTITIONS=( "/dev/mapper/crypt0::ext4:defaults:2::-F:yes" )
refused "selected, no mount point" 'crypt0 is selected in step M. Unassign it there first.'
opened
for record in md0:1:/dev/mapper/crypt0: md0:1:/dev/sda2,/dev/mapper/crypt0: md0:1:/dev/sda2:/dev/mapper/crypt0; do
  RAIDARRAYS=( md1:1:/dev/mapper/crypt00: "$record" )
  refused "pending array [$record]" 'crypt0 is used by RAID array md0. Remove it there first.'
done
opened
echo '/dev/mapper/crypt0 /dev/md0 raid1' >> "$T/tree"
RAIDARRAYS=( md0:1:/dev/mapper/crypt0: )
refused "started array" 'crypt0 is used by RAID array md0, which is started. Stop it in a shell first (mdadm --stop /dev/md0).'
opened
printf '%s\n' '/dev/mapper/crypt0 /dev/md0 raid1' '/dev/md0 /dev/md0p1 part' >> "$T/tree"
RAIDARRAYS=( md1:1:/dev/sda2: md0:1:/dev/mapper/crypt0: )
refused "started array with a partition, after another array" 'crypt0 is used by RAID array md0, which is started. Stop it in a shell first (mdadm --stop /dev/md0).'
opened
echo '/dev/mapper/crypt0 /dev/md10 raid1' >> "$T/tree"
RAIDARRAYS=( md1:1:/dev/mapper/crypt0: )
refused "md10 is started, not md1" 'crypt0 is used by RAID array md1. Remove it there first.'
opened
RAIDARRAYS=( md0:1:/dev/mapper/crypt00: md1:1:: )
script /dev/sda1 Close cancel
luks_setup
eq "in no array" 'cryptsetup close crypt0' "$(changes)"
opened
echo '/dev/mapper/crypt0 /dev/md5 raid1' >> "$T/tree"
RAIDARRAYS=( md5:1:/dev/mapper/crypt0: )
PARTITIONS=( "/dev/md5:/srv:ext4:defaults:2::-F:yes" )
refused "array on it selected" 'crypt0 is selected in step M (/srv). Unassign it there first.'
opened
# selected under another name: as step M takes it, typed by hand
for NAME in /dev/dm-0 "$T/by-id"; do
  ln -sfn /dev/mapper/crypt0 "$T/by-id"
  opened
  PARTITIONS=( "/dev/sda2:/boot:ext4:defaults:2::-F:yes" "$NAME:/:ext4:defaults:1::-F:yes" )
  refused "selected as $NAME" 'crypt0 is selected in step M (/). Unassign it there first.'
  PARTITIONS=( "$NAME::ext4:defaults:1::-F:yes" )
  refused "selected as $NAME, no mount point" 'crypt0 is selected in step M. Unassign it there first.'
  # a volume on it
  opened
  command sed 's/crypt0 crypt/lunar-v1 lvm/' "$T/tree" > "$T/new"
  mv "$T/new" "$T/tree"
  printf '%s\n' /dev/lunar/v1 > "$T/lv"
  ln -sfn /dev/lunar/v1 "$T/by-id"
  : > "$T/blkid"
  block_devices rescan
  eq "volume, not selected" '/dev/lunar/v1 = 100 MB, not encrypted: encrypt it' "$(entries /dev/lunar/v1)"
  PARTITIONS=( "$NAME:/home:ext4:defaults:2::-F:yes" )
  eq "volume selected as $NAME: not to be encrypted" "" "$(entries /dev/lunar/v1)"
  echo '/dev/mapper/lunar-v1 crypto_LUKS' > "$T/blkid"
  eq "locked volume selected as $NAME: not to be encrypted" "" "$(entries /dev/lunar/v1)"
done
# a partition, and one that isn't the selected device
one_disk
ln -sfn /dev/sda1 "$T/by-id"
PARTITIONS=( "$T/by-id:/:ext4:defaults:1::-F:yes" )
eq "partition selected under another name" '/dev/sda2 = 100 MB, not encrypted: encrypt it' \
  "$(entries /dev/sda1 /dev/sda2)"
opened
echo '/dev/sda2 /dev/mapper/crypt1 crypt' >> "$T/tree"
PARTITIONS=( /dev/dm-1:/:ext4:defaults:1::-F:yes "$T/none:/srv:ext4:defaults:2::-F:yes" )
script /dev/sda1 Close cancel
luks_setup
eq "another device selected as /dev/dm-1" 'cryptsetup close crypt0' "$(changes)"
opened
# prepared for LVM, in no group
echo '/dev/mapper/crypt0 LVM2_member' >> "$T/blkid"
script /dev/sda1 Close cancel
luks_setup
eq "no group" 'cryptsetup close crypt0' "$(changes)"

[ $FAILED = 0 ] && echo "PASS"
exit $FAILED
