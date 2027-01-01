# Step M lists the devices anew each time. What is selected stays, also a
# device typed by hand that lsblk doesn't know; only what is gone goes.
. /repo/tests/integration/common.sh

D=$(t_mkdisk 600)
t_mkparts "$D" 100 100 100
t_luks_fixture "${D}p2" "$FIXPASS" crypt0
t_vg_fixture lunar "${D}p3"
t_lv_fixture lunar home 64M
ODD=$ACC_T/odd
mknod "$ODD" b 7 4000 || t_fail "harness: mknod"
lsblk() { [[ ${!#} != "$ODD" ]] && command lsblk "$@"; }

echo "== the first time"
t_fresh_installer
i_run_m
t_eq "nothing selected" 0 "${#PARTITIONS[@]}"

i_e_assign "${D}p1" ext4 /
i_e_assign /dev/mapper/crypt0 ext4 /srv
i_e_assign /dev/lunar/home ext4 /home
i_e_assign - ext4 /opt "$ODD"
i_run_m
t_eq "devices" "${D}p1 /dev/mapper/crypt0 /dev/lunar/home $ODD " \
  "$(printf '%s\n' "${PARTITIONS[@]}" | cut -d: -f1 | tr '\n' ' ')"
before="${PARTITIONS[*]}|$ROOT|$BOOT"

echo "== again"
STEP=7
i_run_m
t_eq "selection" "$before" "${PARTITIONS[*]}|$ROOT|$BOOT"
t_eq "step" 7 "$STEP"
t_expect menu --title 'Partition Selection Menu' --answer New
t_expect input --text 'Enter special device node' --answer "$ODD"
t_expect msgbox --text "Unassigned partition $ODD."
i_run_m
t_eq "records after unassigning" 3 "${#PARTITIONS[@]}"

echo "== one is gone"
cryptsetup close crypt0 || t_fail "harness: close"
t_expect msgbox --text 'No longer there, so no longer selected in step M: /dev/mapper/crypt0.'
i_run_m
t_eq "devices" "${D}p1 /dev/lunar/home " "$(printf '%s\n' "${PARTITIONS[@]}" | cut -d: -f1 | tr '\n' ' ')"
t_pass
