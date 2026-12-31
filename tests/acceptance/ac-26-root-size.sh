# AC-26: root size question
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart

W_GIB=1073741824
t_meminfo 8000000
t_size() { t_expect input --text 'Size in GB (1-222):' --answer "$1"; }

D=$(t_mkdisk 244198)
t_fresh_installer
t_e_layout "$D" lvm
for bad in 0 223 50.5 50G abc ''; do
  t_size "$bad"
  t_expect msg --text 'Enter a whole number from 1 to 222.'
done
t_size 50
t_e_summary "$D" default
t_e_any
express_mkpart "$D" || t_fail "express_mkpart failed"
t_dialogs_done
box='Size in GB (1-222):'
t_eq "prefilled size" 111 "$(t_dlog get init input "$box" 0)"
t_eq "title of the size question" 'Size of the root volume' "$(t_dlog get title input "$box" 0)"
t_contains "size question" "$(t_dlog get ntext input "$box" 0)" \
  'The volume group "lunar" has 222 GB available after swap. Space you don'\''t use now stays free for more volumes, such as /home, or for growing root later.'
t_eq "size of root" $((50 * W_GIB)) "$(t_lv_bytes lunar/root)"
free=$(t_vg_free_bytes lunar)
(( free >= 172 * W_GIB )) || t_fail "the rest is not left free in the group: $free bytes"
t_new_dialogs

t_teardown
D=$(t_mkdisk 244198)
t_fresh_installer
t_e_layout "$D" lvm
t_size 222
t_e_summary "$D" default
t_e_any
express_mkpart "$D" || t_fail "express_mkpart failed with 222"
t_dialogs_done
t_eq "free space with 222" 0 "$(t_vg_free_bytes lunar)"
root=$(t_lv_bytes lunar/root)
(( root >= 222 * W_GIB )) || t_fail "222 does not use all the space: root is $root bytes"
t_pass
