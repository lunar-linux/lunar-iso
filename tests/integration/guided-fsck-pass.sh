# A guided layout gives the fsck pass that step M gives the same filesystems:
# 1 for /, 2 for /boot, 0 for swap (fstab(5): / is checked first).
. /repo/tests/integration/common.sh

D=$(t_mkdisk 3000)
t_bios
t_e_layout "$D" lvm
t_expect input --text 'Size in GB (1-' --answer 1
t_e_summary "$D" default
t_e_any
block_devices init
express_mkpart "$D" || t_fail "express_mkpart failed"
passes=$(for r in "${PARTITIONS[@]}"; do IFS=: read -r _ mnt _ _ pass _ <<< "$r"; echo "$mnt=$pass"; done | sort | tr '\n' ' ')
t_eq "fsck passes" "/=1 /boot=2 swap=0 " "$passes"
t_pass
