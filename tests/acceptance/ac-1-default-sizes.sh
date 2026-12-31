# AC-1: swap, available and default root sizes
# lunar-test: parallel
. "${TESTLIB:?}/lib.sh"
t_need storage_swap_mb storage_available_gb storage_root_default

#         MemTotal  DISK_MB swap  available default
for row in "8000000  244198 16128 222 111" \
           "8388608  244198 16896 221 110" \
           "16300000 244198 18432 219 109" \
           "2000000  10240  1024  8   8" \
           "2000000  1024   102   0   0" \
           "2000000  35333  3533  30  20"; do
  IFS=' ' read -r mem disk swap avail def <<< "$row"
  t_meminfo "$mem"
  t_eq "storage_swap_mb $disk with MemTotal $mem" "$swap" "$(storage_swap_mb "$disk")"
  t_eq "storage_available_gb $disk $swap" "$avail" "$(storage_available_gb "$disk" "$swap")"
  t_eq "storage_root_default $avail" "$def" "$(storage_root_default "$avail")"
done
t_pass
