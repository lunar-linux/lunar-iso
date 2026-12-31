# AC-2: passphrase rules
# lunar-test: parallel
. "${TESTLIB:?}/lib.sh"
t_need passphrase_problem

SHORT='Use at least 8 characters.'
CHARS='Use only unaccented letters, digits, spaces and symbols.'
# the same in the C locale and in a UTF-8 one
for loc in C C.UTF-8; do
  export LC_ALL=$loc
  t_eq "[$loc] lunar123" "" "$(passphrase_problem 'lunar123')"
  t_eq "[$loc] lunar12" "$SHORT" "$(passphrase_problem 'lunar12')"
  t_eq "[$loc] empty" "$SHORT" "$(passphrase_problem '')"
  t_eq "[$loc] lösenord1" "$CHARS" "$(passphrase_problem 'lösenord1')"
  t_eq "[$loc] ö (characters are checked before length)" "$CHARS" "$(passphrase_problem 'ö')"
  t_eq "[$loc] ' My pass 1 '" "" "$(passphrase_problem ' My pass 1 ')"
  t_eq "[$loc] 8 spaces" "" "$(passphrase_problem '        ')"
done
t_pass
