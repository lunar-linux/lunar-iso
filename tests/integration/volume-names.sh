# LVM doesn't check the volume names it reads from a disk, only group names.
# What isn't plain text in them must not reach the dracut configuration, which
# dracut sources as root, nor dialog, and G must not change such a group.
. /repo/tests/integration/common.sh

# lvm_patch DEV OLD NEW: as an attacker writes it, with the checksums
lvm_patch()
{
  timeout 20 python3 - "$@" << 'PY' || t_fail "harness: patching $1"
import sys, struct, zlib
dev, old, new = sys.argv[1], sys.argv[2].encode(), sys.argv[3].encode()
assert len(old) == len(new)
# LVM's CRC: CRC-32 with its own start value and no final inversion
crc = lambda b: zlib.crc32(b, 0xf597a6cf ^ 0xffffffff) ^ 0xffffffff
f = open(dev, 'r+b')
f.seek(4096)
h = bytearray(f.read(512))
assert h[4:20] == b' LVM2 x[5A%r0N*>'
start = struct.unpack_from('<Q', h, 24)[0]
off, size, ck = struct.unpack_from('<QQI', h, 40)
f.seek(start + off)
t = f.read(size)
assert crc(t) == ck and old in t
t = t.replace(old, new)
f.seek(start + off)
f.write(t)
struct.pack_into('<I', h, 56, crc(t))
struct.pack_into('<I', h, 0, crc(h[4:]))
f.seek(4096)
f.write(h)
PY
}
fill() { printf "%${#1}s" | tr ' ' "$2"; }

# the cleanup of the harness can't remove volumes with such names
trap 'timeout 20 vgchange -qq -an evil; rm -rf /dev/evil; t_cleanup_devices >&2' EXIT

CONF=$TARGET/etc/dracut.conf.d/02-storage.conf
mkdir -p "$ACC_T/pwn"
cd "$ACC_T/pwn" || t_fail "harness: cd"

# group evil: a volume with each name, and a good one
BAD=( 'x$(id>PWN)y' 'x`id>PWN`y' '"x;id>PWN;${IFS}"' '--file' )
D=$(t_mkdisk 300)
t_vg_fixture evil "$D"
t_lv_fixture evil good 40M
n=0
for name in "${BAD[@]}"; do
  n=$(( n + 1 ))
  t_lv_fixture evil "$(fill "$name" $n)" 16M
done
timeout 20 vgchange -qq -an evil
n=0
for name in "${BAD[@]}"; do
  n=$(( n + 1 ))
  lvm_patch "$D" "$(fill "$name" $n) {" "$name {"
done
timeout 20 vgchange -qq -ay > /dev/null 2>&1
t_eq "harness: volumes" 5 "$(lvs --noheadings -o lv_path | wc -l)"

echo "== where the user picks"
block_devices init
t_eq "step M" /dev/evil/good "$(menu_list_targets | paste - - | cut -f1)"
t_eq "step Y" /dev/evil/good "$(luks_list_devices | paste - - | cut -f1)"
t_e_g evil
t_expect msgbox --text "Volume group evil has a volume with unusual characters in its name. It can't be changed here."
i_run_g

echo "== typed by hand"
for dev in $(lvs --noheadings -o lv_path | sed 's/^ *//; s/ *$//'); do
  for typed in "$dev" "/dev/dm-$(( $(stat -Lc %Lr "$dev") ))"; do
    if [ "$dev" == /dev/evil/good ]; then
      i_e_assign - ext4 / "$typed"
    else
      t_expect menu --title 'Partition Selection Menu' --answer New
      t_expect input --text 'Enter special device node' --answer "$typed"
      t_expect msgbox --text "Device $typed is a volume with unusual characters in its name. It can't be used here."
    fi
    PARTITIONS=()
    partition_update_targets
    i_run_m
    t_eq "$typed: selected" "$([ "$dev" != /dev/evil/good ] || echo "$dev")" "$(cut -d: -f1 <<< "${PARTITIONS[0]}")"
  done
done

echo "== the configuration"
for dev in $(lvs --noheadings -o lv_path | sed 's/^ *//; s/ *$//'); do
  [ "$dev" != /dev/evil/good ] || continue
  [ -b "$dev" ] || t_fail "harness: $dev is not active"
  PARTITIONS=( "$dev:/:ext4:defaults:1::-F:yes" )
  out=$(storage_write_config 2>> "$LOG")
  # its device-mapper name is that of volume file in group evil--, which
  # doesn't exist
  if [ "$dev" != /dev/evil/--file ]; then
    t_eq "$dev: reported" "Volume $dev has unusual characters in its name, so the new system can't find it at boot." "$out"
  fi
  t_eq "$dev: 02-storage.conf" 'add_dracutmodules+=" lvm "' "$(grep -v '^#' "$CONF")"
  ( IFS=$' \t\n'; . "$CONF" )
done
PARTITIONS=( "$(t_rec /dev/evil/good / ext4)" )
t_eq "good: problems" "" "$(storage_write_config 2>> "$LOG")"
i_dracut_is 'add_dracutmodules+=" lvm "' 'kernel_cmdline+=" rd.lvm.lv=evil/good "'
t_eq "commands in names that ran" "" "$(ls -A "$ACC_T/pwn")"
cd /
t_pass
