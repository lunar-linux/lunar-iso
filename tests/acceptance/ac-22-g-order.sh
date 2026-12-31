# AC-22: order in G
. "${TESTLIB:?}/lib.sh"
t_need lvm_setup

D=$(t_mkdisk 1700)
t_mkparts "$D" 1028 516
P=${D}p1
t_vg_fixture lunar "$P"
t_lv_fixture lunar root 300M
t_lv_fixture lunar home 300M
t_vg_fixture data "${D}p2"

block_devices init
t_e_g lunar
t_e_group lunar cancel
t_e_g cancel
lvm_setup
t_dialogs_done
t_eq "entries of G" $'data\nlunar\nNew group' "$(t_dlog get tags menu "$GTITLE" 0)"
t_eq "labels in G" $'data\t0.5 GB, 0.5 GB free\nlunar\t1.0 GB, 0.4 GB free\nNew group\tCreate a volume group' \
  "$(t_dlog get items menu "$GTITLE" 0)"
G='Volume group "lunar" ('
t_eq "title of the group menu" 'Volume group "lunar" (1.0 GB, 0.4 GB free)' "$(t_dlog get title menu "$G" 0)"
t_eq "entries of group lunar" "home"$'\n'"root"$'\n'"$P"$'\nNew volume\nAdd disk\nDelete group' \
  "$(t_dlog get tags menu "$G" 0)"
t_eq "labels of group lunar" \
  $'home\t0.3 GB, logical volume\nroot\t0.3 GB, logical volume\n'"$P"$'\t1.0 GB, disk in this group\nNew volume\tCreate a logical volume\nAdd disk\tAdd a partition, RAID array or encrypted device\nDelete group\tDelete the group and its volumes' \
  "$(t_dlog get items menu "$G" 0)"
t_pass
