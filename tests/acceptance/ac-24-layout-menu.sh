# AC-24: the layout menu
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart

D=$(t_mkdisk 3072)
t_mkparts "$D" 100
t_ext4_fixture "${D}p1"
t_mark_fs "${D}p1"
before=$(t_checksum "$D")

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
}

t_e_layout "$D" cancel
t_cancelled "Cancel at the layout menu"
t_eq "entries of the layout menu" \
  $'standard\tPlain partitions\nencrypted\tEverything except /boot encrypted\nlvm\tLVM: volumes can be added and resized\nencrypted-lvm\tLVM, with everything except /boot encrypted' \
  "$(t_dlog get items menu "$(t_LAYOUT_TITLE "$D")")"
default=$(t_dlog get default_item menu "$(t_LAYOUT_TITLE "$D")")
[ -z "$default" ] || t_eq "preselected layout" standard "$default"
t_new_dialogs

t_e_layout "$D" encrypted
t_e_pw cancel
t_cancelled "Cancel at the passphrase"
t_new_dialogs

t_e_layout "$D" encrypted
t_e_pw lunar123
t_e_pw2 cancel
t_cancelled "Cancel at the second passphrase question"
t_new_dialogs

t_e_layout "$D" lvm
t_expect input --text 'Size in GB (1-' --answer cancel
t_cancelled "Cancel at the size"
t_new_dialogs

t_e_layout "$D" standard
t_e_summary "$D" no
t_cancelled "No at the summary (standard)"
t_new_dialogs

t_e_layout "$D" lvm
t_e_questions lvm
t_e_summary "$D" no
t_cancelled "No at the summary (lvm)"
t_new_dialogs

t_e_layout "$D" encrypted
t_e_questions encrypted
t_e_summary "$D" no
t_cancelled "No at the summary (encrypted)"
t_pass
