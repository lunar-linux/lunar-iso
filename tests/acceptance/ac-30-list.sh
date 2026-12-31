# AC-30: several groups and devices are listed by name, groups first
. "${TESTLIB:?}/lib.sh"
t_need partition_discs

D=$(t_mkdisk 900)
t_mkparts "$D" 300 300
# made in the opposite order of the names: lunar on crypt1, then data on crypt0
t_luks_fixture "${D}p1" "$FIXPASS" crypt1
t_vg_fixture lunar /dev/mapper/crypt1
t_lv_fixture lunar root 64M
t_luks_fixture "${D}p2" "$FIXPASS" crypt0
t_vg_fixture data /dev/mapper/crypt0
t_lv_fixture data d1 64M

W_CLOSED='They will be closed first.'
Q="$D holds volume group data (d1), volume group lunar (root), encrypted device crypt0 and encrypted device crypt1. $W_CLOSED Continue?"

STEP=3
block_devices init
t_expect menu --title 'Disk Selection Menu' --answer "$D"
t_expect menu --title 'Partitioning Menu' --answer cfdisk
t_expect yesno --text 'Are you certain that you want to run' --answer yes --optional --group p
t_expect yesno --text "$W_CLOSED" --answer default --group p
partition_discs
t_dialogs_done
t_eq "question" "$Q" "$(t_dlog get ntext yesno "$W_CLOSED")"
t_defaultno "$W_CLOSED"
[ ! -e "$ACC_T/cfdisk.log" ] || t_fail "No, yet cfdisk was started"
t_pass
