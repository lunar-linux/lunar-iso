# AC-28: group name in guided layouts
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart

other=$(t_mkdisk 300)
t_mkparts "$other" 200
t_vg_fixture lunar "${other}p1"
t_lv_fixture lunar keep 64M
t_state() { timeout 20 vgs --noheadings -o vg_uuid,vg_seqno,pv_name,lv_name lunar | tr -s ' \n'; }
before=$(t_state)

D=$(t_mkdisk 10240)
t_fresh_installer
t_e_layout "$D" lvm
t_e_questions lvm
t_e_summary "$D" default
t_e_any
express_mkpart "$D" || t_fail "express_mkpart failed"
t_dialogs_done

t_vg_exists lunar1 || t_fail "there is no group lunar1"
[[ $(t_pvs_of lunar1) == "$D"* ]] || t_fail "lunar1 is not on $D: $(t_pvs_of lunar1)"
t_eq "volumes of lunar1" "root swap " "$(t_lvs_of lunar1)"
t_record /
t_eq "/ device" /dev/lunar1/root "$DEV"
t_record swap
t_eq "swap device" /dev/lunar1/swap "$DEV"
t_eq "group lunar" "$before" "$(t_state)"
t_pass
