# AC-40: menu entries
. "${TESTLIB:?}/lib.sh"
t_need install_menu

D=$(t_mkdisk 300)
t_mkparts "$D" 200
block_devices init
W_MAIN='Lunar Linux install menu'

# the first call sets the menu up (and starts at step 1)
t_expect menu --title "$W_MAIN" --answer F
install_menu
t_new_dialogs

# choose ENTRY - from the main menu at step 3; the expected screen follows
t_choose() { t_expect menu --title "$W_MAIN" --answer "$1"; }
t_opened()
{
  install_menu
  t_dialogs_done
  t_new_dialogs
}

for guide in on off; do
  GUIDE=$guide

  STEP=3
  t_choose Y
  t_e_y cancel
  install_menu
  t_dialogs_done
  items=$(t_dlog get items menu "$W_MAIN")
  t_eq "[guided $guide] order of W, Y, G and M" "W Y G M" \
    "$(cut -f1 <<< "$items" | grep -xE 'W|Y|G|M' | paste -sd' ' -)"
  t_eq "[guided $guide] label of Y" 'Encrypt a partition or volume (LUKS)' "$(sed -n 's/^Y\t//p' <<< "$items")"
  t_eq "[guided $guide] label of G" 'Setup LVM volume groups and volumes' "$(sed -n 's/^G\t//p' <<< "$items")"
  t_new_dialogs

  STEP=3
  t_choose G
  t_e_g cancel
  t_opened

  STEP=3
  t_choose W
  t_expect menu --text 'Select an option' --answer cancel
  t_opened

  STEP=3
  DONE_PARTITIONING=''
  t_choose M
  t_expect yesno --text 'Are you done making partitions?' --answer no
  t_opened
done
t_pass
