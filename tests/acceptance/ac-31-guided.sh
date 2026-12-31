# AC-31: keymap changed after a passphrase set by a guided layout
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart keymap_menu
t_meminfo 2000000

D=$(t_mkdisk 3072)
KEYMAP=us
t_fresh_installer
t_e_layout "$D" encrypted
t_e_questions encrypted
t_e_summary "$D" default
t_e_any
express_mkpart "$D" || t_fail "express_mkpart failed"
t_dialogs_done
t_new_dialogs

W_MSG='Your passphrase was set with keymap us. At boot you will type it with sv-latin1.'
t_expect menu --title 'Keymap Selection Menu' --answer sv-latin1
t_expect msgbox --text "$W_MSG"
keymap_menu
t_dialogs_done
t_eq "message" "$W_MSG" "$(t_dlog get ntext msgbox 'Your passphrase was set')"
t_pass
