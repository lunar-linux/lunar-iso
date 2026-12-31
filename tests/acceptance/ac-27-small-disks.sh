# AC-27: small disks
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart
t_meminfo 2000000

t_too_small() # LAYOUT
{
  local D before rc
  t_teardown
  D=$(t_mkdisk 1024)
  before=$(t_checksum "$D")
  t_fresh_installer
  PARTITIONS=( "/dev/other1:/home:ext4:defaults:2::-F:no" )
  t_e_layout "$D" "$1"
  [[ $1 != encrypted* ]] || { t_e_pw lunar123 --optional; t_e_pw2 lunar123 --optional; }
  t_expect msg --text 'This disk is too small.'
  t_expect menu --title "$(t_LAYOUT_TITLE "$D")" --answer cancel --optional
  express_mkpart "$D"
  rc=$?
  t_dialogs_done
  t_eq "$1, 1024 MB: return status" 1 "$rc"
  t_eq "$1, 1024 MB: the disk" "$before" "$(t_checksum "$D")"
  t_eq "$1, 1024 MB: PARTITIONS" "/dev/other1:/home:ext4:defaults:2::-F:no" "${PARTITIONS[*]}"
  t_no_crypt || t_fail "$1, 1024 MB: a device was opened"
  t_new_dialogs
}

t_one_gb() # LAYOUT
{
  local D last end root
  t_teardown
  D=$(t_mkdisk 2200)
  t_fresh_installer
  t_e_layout "$D" "$1"
  t_e_questions "$1" none
  t_e_summary "$D" default
  t_e_any
  express_mkpart "$D" || t_fail "$1, 2200 MB: express_mkpart failed"
  t_dialogs_done
  last=$(t_partitions_of "$D" | tail -n 1)
  IFS=$'\t' read -r _ _ end _ <<< "$last"
  # GPT and alignment need less than 2 MiB at the end
  (( end >= 2198 * 1048576 )) || t_fail "$1, 2200 MB: root does not get everything: ends at $end"
  case $1 in
    encrypted)
      t_record /
      t_eq "$1: / device" /dev/mapper/crypt0 "$DEV"
      ;;
    *)
      t_eq "$1, 2200 MB: free space in the group" 0 "$(t_vg_free_bytes lunar)"
      # 2200 MB less the BIOS boot partition, /boot, 220 MB swap and the
      # GPT, LUKS and LVM overhead
      root=$(t_lv_bytes lunar/root)
      (( root >= 1420 * 1048576 && root <= 1480 * 1048576 )) ||
        t_fail "$1, 2200 MB: root does not get everything: $root bytes"
      t_record /
      t_eq "$1: / device" /dev/lunar/root "$DEV"
      ;;
  esac
  t_new_dialogs
}

for layout in lvm encrypted encrypted-lvm; do
  ( t_too_small "$layout" ) || exit 1
done
for layout in lvm encrypted encrypted-lvm; do
  ( t_one_gb "$layout" ) || exit 1
done
t_pass
