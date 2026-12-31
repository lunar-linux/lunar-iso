# AC-3: group and volume names
# lunar-test: parallel
. "${TESTLIB:?}/lib.sh"
t_need lvm_name_problem

BAD='Use a letter first, then letters, digits or _, 32 characters at most.'
a32=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
t_eq "length of the fixture" 32 "${#a32}"
for name in data_1 Home "$a32"; do
  t_eq "valid name <$name>" "" "$(lvm_name_problem "$name")"
done
for name in "${a32}a" lunar-vg 1data 'my group' ''; do
  t_eq "invalid name <$name>" "$BAD" "$(lvm_name_problem "$name")"
done
t_pass
