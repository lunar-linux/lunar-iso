# AC-16: names typed in G follow the rules of the "Names" texts
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

W_GROUP='Name of the new volume group:'
W_VOLUME='Name of the new volume:'
W_BAD='Use a letter first, then letters, digits or _, 32 characters at most.'

D=$(t_mkdisk 2000)
t_mkparts "$D" 300 1500
P=${D}p1 S=${D}p2

# a bad group name: the message, and no group. Whether the name is then
# asked again or G is shown is left open.
for name in lunar-vg 1data; do
  block_devices init
  t_e_g 'New group'
  t_expect input --text "$W_GROUP" --answer "$name"
  t_expect msg --text "$W_BAD"
  t_expect input --text "$W_GROUP" --answer cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
  t_eq "groups after the name $name" "" "$(timeout 20 vgs --noheadings -o vg_name | tr -d ' ')"
  t_eq "content of $P after the name $name" "" "$(t_content "$P")"
  t_new_dialogs
done

# a bad volume name
t_vg_fixture lunar "$S"
block_devices init
t_e_g lunar
t_e_group lunar 'New volume'
t_expect input --text "$W_VOLUME" --answer my-lv
t_expect msg --text "$W_BAD"
t_expect input --text "$W_VOLUME" --answer cancel --optional
t_e_group lunar cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "volumes after the name my-lv" "" "$(t_lvs_of lunar)"
t_pass
