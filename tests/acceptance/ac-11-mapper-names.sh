# AC-11: names of opened devices
. "${TESTLIB:?}/lib.sh"
t_need luks_open luks_close

D=$(t_mkdisk 200)
t_mkparts "$D" 40 40 40
for p in 1 2 3; do t_luks_fixture "${D}p$p"; done

a=$(printf %s "$FIXPASS" | luks_open "${D}p1") || t_fail "luks_open A failed"
t_eq "name of A" crypt0 "$a"
b=$(printf %s "$FIXPASS" | luks_open "${D}p2") || t_fail "luks_open B failed"
t_eq "name of B" crypt1 "$b"
luks_close "$a" || t_fail "luks_close $a failed"
! t_dm_exists crypt0 || t_fail "crypt0 is still open after luks_close"
c=$(printf %s "$FIXPASS" | luks_open "${D}p3") || t_fail "luks_open C failed"
t_eq "name of C" crypt0 "$c"
t_eq "device of crypt0" "${D}p3" "$(t_crypt_dev crypt0)"
t_eq "device of crypt1" "${D}p2" "$(t_crypt_dev crypt1)"
t_pass
