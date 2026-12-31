# AC-31: keymap changed after the passphrase
. "${TESTLIB:?}/lib.sh"
t_need keymap_menu luks_setup

D=$(t_mkdisk 600)
t_mkparts "$D" 200 200

t_keymap() { t_expect menu --title 'Keymap Selection Menu' --answer "$1"; }
t_set_passphrase() # DEVICE
{
  block_devices init
  t_e_y "$1"
  t_expect yesno --text "Encrypting erases everything on $1. Continue?" --answer yes
  t_e_pw lunar123
  t_e_pw2 lunar123
  t_expect msgbox --text "$1 is encrypted and open as"
  t_e_y cancel
  luks_setup
  t_dialogs_done
  t_new_dialogs
}
t_msg() { echo "Your passphrase was set with keymap $1. At boot you will type it with $2."; }

# no passphrase yet: no message
(
  KEYMAP=us
  t_keymap sv-latin1
  keymap_menu
  t_keymap us
  keymap_menu
  t_dialogs_done
) || exit 1
t_new_dialogs

(
  KEYMAP=us
  t_set_passphrase "${D}p1"
  t_keymap sv-latin1
  t_expect msgbox --text "$(t_msg us sv-latin1)"
  keymap_menu
  t_dialogs_done
  t_eq "message" "$(t_msg us sv-latin1)" "$(t_dlog get ntext msgbox 'Your passphrase was set')"
  t_eq "KEYMAP" sv-latin1 "$KEYMAP"
  t_new_dialogs
  t_keymap us
  keymap_menu
  t_dialogs_done
) || exit 1
t_new_dialogs

# set while no keymap was chosen
(
  unset KEYMAP
  t_set_passphrase "${D}p2"
  t_keymap sv-latin1
  t_expect msgbox --text "$(t_msg defkeymap sv-latin1)"
  keymap_menu
  t_dialogs_done
) || exit 1
t_new_dialogs
t_pass
