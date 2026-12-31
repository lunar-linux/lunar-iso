# AC-9: passphrase entry loop
. "${TESTLIB:?}/lib.sh"
t_need luks_setup

D=$(t_mkdisk 600)
t_mkparts "$D" 400
P=${D}p1
before=$(t_checksum "$P")
Q="Encrypting erases everything on $P. Continue?"

# Cancel at either question: nothing changed, back in the Y menu
block_devices init
t_e_y "$P"
t_expect yesno --text "$Q" --answer yes
t_e_pw cancel
t_e_y cancel
luks_setup
t_dialogs_done
t_eq "$P changed after Cancel at the first question" "$before" "$(t_checksum "$P")"
t_new_dialogs

block_devices init
t_e_y "$P"
t_expect yesno --text "$Q" --answer yes
t_e_pw lunar123
t_e_pw2 cancel
t_e_y cancel
luks_setup
t_dialogs_done
t_eq "$P changed after Cancel at the second question" "$before" "$(t_checksum "$P")"
t_no_crypt || t_fail "a device was opened after Cancel"
t_new_dialogs

block_devices init
t_e_y "$P"
t_expect yesno --text "$Q" --answer yes
t_e_pw short
t_e_pw2 short --optional
t_expect msg --text 'Use at least 8 characters.'
t_e_pw lunar123
t_e_pw2 lunar124
t_expect msg --text 'Passphrases did not match, please enter them again.'
t_e_pw ' My pass 1 '
t_e_pw2 ' My pass 1 '
t_expect msgbox --text "$P is encrypted and open as /dev/mapper/crypt0."
t_e_y cancel
luks_setup
t_dialogs_done
t_insecure_passwords
t_check "$P does not open with ' My pass 1 '" t_opens_with "$P" ' My pass 1 '
t_check_not "$P opens with 'My pass 1' (outer spaces lost)" t_opens_with "$P" 'My pass 1'
t_pass
