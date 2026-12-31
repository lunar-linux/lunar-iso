# AC-23: existing groups with hyphens
. "${TESTLIB:?}/lib.sh"

D=$(t_mkdisk 400)
t_mkparts "$D" 300
t_vg_fixture my-vg "${D}p1"
t_lv_fixture my-vg my-lv 200M
t_ext4_fixture /dev/my-vg/my-lv

t_eq "devices of step M" /dev/my-vg/my-lv "$(t_targets | cut -f1)"
t_pass
