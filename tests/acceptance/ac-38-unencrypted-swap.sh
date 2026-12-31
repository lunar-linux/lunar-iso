# AC-38: unencrypted swap
. "${TESTLIB:?}/lib.sh"
t_need swap_problem transfer

D=$(t_mkdisk 900)
t_mkparts "$D" 100 100 200 300
t_ext4_fixture "${D}p1"
PLAIN=${D}p1 SWAPPART=${D}p2
timeout 20 mkswap "$SWAPPART" > /dev/null || t_fail "harness: mkswap"
t_luks_fixture "${D}p3" "$FIXPASS" crypt0
t_ext4_fixture /dev/mapper/crypt0
t_luks_fixture "${D}p4" "$FIXPASS" crypt1
t_vg_fixture lunar /dev/mapper/crypt1
t_lv_fixture lunar root 64M
t_lv_fixture lunar swap 64M
t_ext4_fixture /dev/lunar/root
timeout 20 mkswap /dev/lunar/swap > /dev/null || t_fail "harness: mkswap"
t_fake_failing_mkfs
BOOTLOADER=none
W_Q='Swap is not encrypted, so passwords and keys in memory can end up readable on disk. Continue?'
W_READY='You should now be ready to install'
W_SURE='Are you ready to install lunar?'

# row NAME yes|no SWAPFILE RECORD...
t_row()
{
  local name=$1 question=$2 r before
  SWAPFILE=$3 SWAPSIZE='' SWAP_ENABLED=''
  [ -z "$SWAPFILE" ] || SWAPSIZE=64
  shift 3
  PARTITIONS=( "$@" )
  ROOT='' BOOT=''
  for r in "$@"; do
    case $r in
      *:/:*) ROOT=${r%%:*} BOOT=${r%%:*} ;;
      *:swap:*) SWAP_ENABLED=1 ;;
    esac
  done
  STEP=7
  block_devices init
  rm -f "$ACC_T/mkfs.log"

  if [ "$question" = yes ]; then
    t_contains "$name: swap_problem" "$(t_norm "$(swap_problem)")" 'Swap is not encrypted'
    # asked, and No by default, also with confirmations off
    for CONFIRM in on off; do
      STEP=7
      before=$(t_checksum "$D")
      t_expect msgbox --text "$W_READY" --optional --group t
      t_expect yesno --text "$W_SURE" --answer yes --optional --group t
      t_expect yesno --text "$W_Q" --answer default --group t
      transfer
      t_dialogs_done
      t_defaultno "$W_Q"
      [ ! -e "$ACC_T/mkfs.log" ] || t_fail "$name [CONFIRM=$CONFIRM]: No, yet: $(cat "$ACC_T/mkfs.log")"
      t_eq "$name [CONFIRM=$CONFIRM]: the disk after No" "$before" "$(t_checksum "$D")"
      t_new_dialogs
    done
    CONFIRM=on
  else
    t_eq "$name: swap_problem" "" "$(swap_problem)"
    t_expect msgbox --text "$W_READY" --optional
    t_expect yesno --text "$W_SURE" --answer yes
    t_expect msgbox --text 'simulated failure'
    transfer
    t_dialogs_done
    [ -s "$ACC_T/mkfs.log" ] || t_fail "$name: step T did not go on to format"
  fi
  t_new_dialogs
}

t_row "/ encrypted, plain swap partition" yes "" \
  "$(t_rec /dev/mapper/crypt0 / ext4)" "$(t_rec "$SWAPPART" swap swap)"
t_row "/home encrypted, /swapfile on plain /" yes /swapfile \
  "$(t_rec "$PLAIN" / ext4)" "$(t_rec /dev/mapper/crypt0 /home ext4)"
t_row "/ encrypted, /swapfile" no /swapfile "$(t_rec /dev/mapper/crypt0 / ext4)"
t_row "/ and swap in one encrypted group" no "" \
  "$(t_rec /dev/lunar/root / ext4)" "$(t_rec /dev/lunar/swap swap swap)"
t_row "/ encrypted, no swap" no "" "$(t_rec /dev/mapper/crypt0 / ext4)"
t_row "nothing encrypted, plain swap partition" no "" \
  "$(t_rec "$PLAIN" / ext4)" "$(t_rec "$SWAPPART" swap swap)"
t_pass
