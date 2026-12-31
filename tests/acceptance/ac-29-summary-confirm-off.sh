# AC-29: with confirmations off there is no summary question
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart
t_meminfo 2000000
CONFIRM=off

# carried_out LAYOUT PARTITIONS
t_carried_out()
{
  local D root rc
  t_teardown
  D=$(t_mkdisk 3072)
  t_fresh_installer
  t_e_layout "$D" "$1"
  t_e_questions "$1"
  t_e_any
  express_mkpart "$D"
  rc=$?
  t_dialogs_done
  t_eq "$1: return status with confirmations off" 0 "$rc"
  t_eq "$1: summaries shown with confirmations off" 0 "$(t_dlog count "$(t_SUMMARY "$D")")"
  t_eq "$1: partitions" "$2" "$(t_partitions_of "$D" | wc -l | tr -d ' ')"
  root=$(t_partitions_of "$D" | cut -f1 | sed -n 3p)
  [ "$1" = standard ] || root=/dev/lunar/root
  t_record /
  t_eq "$1: / device" "$root" "$DEV"
  t_eq "$1: ROOT" "$root" "$ROOT"
  t_eq "$1: STEP" 6 "$STEP"
  t_new_dialogs
}

# BIOS boot, /boot, root and swap; then BIOS boot, /boot and one LUKS partition
( t_carried_out standard 4 ) || exit 1
( t_carried_out encrypted-lvm 3 ) || exit 1
t_pass
