# Sourced by the storage_write_config tests.

# select_ DEV MNT [DEV MNT ...] - PARTITIONS and ROOT as step M sets them
t_select_()
{
  PARTITIONS=()
  ROOT='' BOOT=''
  while [ $# -gt 0 ]; do
    PARTITIONS+=( "$(t_rec "$1" "$2" ext4)" )
    [ "$2" != / ] || ROOT=$1 BOOT=$1
    shift 2
  done
}

t_write_config()
{
  # only what an earlier call may have written
  rm -f "${TARGET:?}/etc/crypttab" "${TARGET:?}/etc/mdadm.conf" \
    "${TARGET:?}/etc/dracut.conf.d/02-storage.conf" "${TARGET:?}/etc/dracut.conf.d/02-raid.conf"
  block_devices init
  storage_write_config >> "$LOG" 2>&1 || t_fail "storage_write_config failed: $(tail -n 3 "$LOG")"
  t_dialogs_done
}
