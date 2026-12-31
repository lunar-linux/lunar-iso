# AC-39: repeating step T
. "${TESTLIB:?}/lib.sh"
t_need luks_setup transfer

D=$(t_mkdisk 600)
t_mkparts "$D" 400
P=${D}p1
# crypt0 as the user makes it: in step Y
block_devices init
t_e_y "$P"
t_expect yesno --text "Encrypting erases everything on $P. Continue?" --answer yes
t_e_pw lunar123
t_e_pw2 lunar123
t_expect msgbox --text "$P is encrypted and open as /dev/mapper/crypt0."
t_e_y cancel
luks_setup
t_dialogs_done
t_new_dialogs

t_fake_failing_mkfs
BOOTLOADER=none
PARTITIONS=( "$(t_rec /dev/mapper/crypt0 / ext4)" )
ROOT=/dev/mapper/crypt0 BOOT=/dev/mapper/crypt0
block_devices use /dev/mapper/crypt0

for attempt in first second; do
  STEP=7
  rm -f "$ACC_T/mkfs.log"
  t_expect msgbox --text 'You should now be ready to install' --optional
  t_expect yesno --text 'Are you ready to install lunar?' --answer yes
  t_expect msgbox --text 'simulated failure'
  transfer
  t_dialogs_done
  grep -q '/dev/mapper/crypt0' "$ACC_T/mkfs.log" 2> /dev/null || t_fail "$attempt attempt: crypt0 was not formatted"
  t_dm_exists crypt0 || t_fail "$attempt attempt: crypt0 was closed"
  t_eq "$attempt attempt: device below crypt0" "$P" "$(t_crypt_dev crypt0)"
  t_eq "$attempt attempt: passphrase questions" 0 "$(t_dlog n password)"
  t_new_dialogs
done
t_pass
