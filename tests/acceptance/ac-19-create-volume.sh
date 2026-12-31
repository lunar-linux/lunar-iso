# AC-19: creating a volume
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

W_NAME='Name of the new volume:'
W_GIB=1073741824
D=$(t_mkdisk 6000)
t_mkparts "$D" 5636
t_vg_fixture lunar "${D}p1"
t_eq "harness: free bytes of the fixture" 5905580032 "$(t_vg_free_bytes lunar)"

t_new_volume()
{ # NAME
  block_devices init
  t_e_g lunar
  t_e_group lunar 'New volume'
  t_expect input --text "$W_NAME" --answer "$1"
}
t_size() { t_expect input --text "Size in GB (1-$1):" --answer "$2"; }
t_finish()
{
  t_e_any
  t_e_group lunar cancel --optional
  t_e_g cancel
  lvm_setup
  t_dialogs_done
}
t_remove() { timeout 20 lvremove -qq -y "lunar/$1" || t_fail "harness: lvremove $1"; }

t_new_volume home
t_size 5 2
t_finish
t_eq "prefilled size" 5 "$(t_dlog get init input 'Size in GB (1-5):')"
t_eq "size of a 2 GB volume" $((2 * W_GIB)) "$(t_lv_bytes lunar/home)"
t_remove home
t_new_dialogs

t_new_volume home
t_size 5 5
t_finish
t_eq "size 5 takes all the free space" 5905580032 "$(t_lv_bytes lunar/home)"
t_eq "free space left" 0 "$(t_vg_free_bytes lunar)"
t_remove home
t_new_dialogs

t_new_volume home
for bad in 0 6 1.5 2G abc ''; do
  t_size 5 "$bad"
  t_expect msg --text 'Enter a whole number from 1 to 5.'
done
t_size 5 2
t_finish
t_eq "volumes after the bad sizes" "home " "$(t_lvs_of lunar)"
t_eq "size after the bad sizes" $((2 * W_GIB)) "$(t_lv_bytes lunar/home)"
t_new_dialogs

# the same name again, then one differing in case
t_new_volume home
t_expect msg --text 'lunar already has a volume called home.'
t_e_group lunar 'New volume' --optional
t_expect input --text "$W_NAME" --answer Home
t_size 3 1
t_finish
t_eq "volumes" "Home home " "$(timeout 20 lvs --noheadings -o lv_name lunar | tr -d ' ' | LC_ALL=C sort | tr '\n' ' ')"
t_new_dialogs

# 512 MB left
t_remove Home
t_lv_fixture lunar fill 3072M
block_devices init
t_e_g lunar
t_e_group lunar 'New volume'
t_expect input --text "$W_NAME" --answer more --optional
t_expect msg --text 'There is less than 1 GB free in this group.'
t_e_group lunar cancel --optional
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "volumes with less than 1 GB free" "fill home " "$(t_lvs_of lunar)"
t_pass
