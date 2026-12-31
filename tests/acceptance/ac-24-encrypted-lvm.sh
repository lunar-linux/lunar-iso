# AC-24: cancelling the encrypted-lvm layout changes nothing
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart

D=$(t_mkdisk 3072)
t_mkparts "$D" 100
t_ext4_fixture "${D}p1"
t_mark_fs "${D}p1"
before=$(t_checksum "$D")
W_SIZE='Size in GB (1-'

# cancelled WHERE - run express_mkpart with the expected dialogs
t_cancelled()
{
  local rc keep
  PARTITIONS=( "/dev/other1:/home:ext4:defaults:2::-F:no" )
  keep="${PARTITIONS[*]}"
  block_devices init
  express_mkpart "$D"
  rc=$?
  t_dialogs_done
  t_eq "$1: return status" 1 "$rc"
  t_eq "$1: PARTITIONS" "$keep" "${PARTITIONS[*]}"
  t_eq "$1: the disk" "$before" "$(t_checksum "$D")"
  t_no_crypt || t_fail "$1: a device was left open"
  ! t_vg_exists lunar || t_fail "$1: a volume group was left behind"
  t_new_dialogs
}

# each case in a subshell, so that no passphrase is carried over; the
# passphrase and the size may be asked in either order
(
  t_e_layout "$D" encrypted-lvm
  t_expect input --text "$W_SIZE" --optional --group q
  t_e_pw cancel --group q
  t_cancelled "Cancel at the passphrase (encrypted-lvm)"
) || exit 1
t_new_dialogs
(
  t_e_layout "$D" encrypted-lvm
  t_expect input --text "$W_SIZE" --optional --group q
  t_e_pw lunar123 --group q
  t_e_pw2 cancel --group q
  t_cancelled "Cancel at the second passphrase question (encrypted-lvm)"
) || exit 1
t_new_dialogs
(
  t_e_layout "$D" encrypted-lvm
  t_e_pw lunar123 --optional --group q
  t_e_pw2 lunar123 --optional --group q
  t_expect input --text "$W_SIZE" --answer cancel --group q
  t_cancelled "Cancel at the size (encrypted-lvm)"
) || exit 1
t_new_dialogs
(
  t_e_layout "$D" encrypted-lvm
  t_e_questions encrypted-lvm
  t_e_summary "$D" no
  t_cancelled "No at the summary (encrypted-lvm)"
) || exit 1
t_new_dialogs
t_pass
