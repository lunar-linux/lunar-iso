# AC-4: displayed sizes
# lunar-test: parallel
. "${TESTLIB:?}/lib.sh"
t_need nice_size

t_eq "nice_size 256060514304" '238.5 GB' "$(nice_size 256060514304)"
t_eq "nice_size 118111600640" '110.0 GB' "$(nice_size 118111600640)"
t_eq "nice_size 512000000" '0.5 GB' "$(nice_size 512000000)"
t_eq "nice_size 1048576" '1 MB' "$(nice_size 1048576)"
t_pass
