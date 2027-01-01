# AC-8: "an" before ext2, ext3, ext4 and xfs, else "a"; names as blkid's
. "${TESTLIB:?}/lib.sh"
t_need luks_setup
OLD='Old data is not overwritten: parts of it can stay readable until new data replaces it.'

D=$(t_mkdisk 1200)
t_mkparts "$D" 100 100 100 100
timeout 20 mkfs.ext2 -q -F "${D}p1" || t_fail "harness: mkfs.ext2"
timeout 20 mkfs.ext3 -q -F "${D}p2" || t_fail "harness: mkfs.ext3"
timeout 20 mkfs.vfat "${D}p3" > /dev/null || t_fail "harness: mkfs.vfat"
# the image has no mkfs.xfs: write a version 4 superblock that blkid accepts
python3 - "${D}p4" << 'PY' || t_fail "harness: xfs superblock"
import struct, sys
sb = bytearray(512)
def put(off, fmt, val):
    struct.pack_into('>' + fmt, sb, off, val)
sb[0:4] = b'XFSB'
put(4, 'I', 4096)      # block size
put(8, 'Q', 25600)     # blocks
put(80, 'I', 1)        # realtime extent size
put(84, 'I', 6400)     # blocks per group
put(88, 'I', 4)        # groups
put(100, 'H', 4)       # version
put(102, 'H', 512)     # sector size
put(104, 'H', 256)     # inode size
put(106, 'H', 16)      # inodes per block
sb[120:127] = bytes([12, 9, 8, 4, 13, 0, 0])  # the logarithms
sb[127] = 25           # inode space percentage
with open(sys.argv[1], 'r+b') as f:
    f.write(sb)
PY

# device, the name blkid prints, article
set -- "${D}p1" ext2 an "${D}p2" ext3 an "${D}p3" vfat a "${D}p4" xfs an
block_devices init
questions=()
while [ $# -gt 0 ]; do
  t_eq "harness: blkid type of $1" "$2" "$(t_content "$1")"
  q="$1 contains $3 $2 filesystem. Encrypting erases everything on it. Continue?"
  t_e_y "$1"
  t_expect yesno --text 'Encrypting erases everything' --answer default
  questions+=( "$q" )
  shift 3
done
t_e_y cancel
luks_setup
t_dialogs_done
n=0
for q in "${questions[@]}"; do
  t_eq "question $((n + 1))" "$q $OLD $SENT" "$(t_dlog get ntext yesno 'Encrypting erases everything' "$n")"
  n=$((n + 1))
done
t_no_crypt || t_fail "a device was opened"
t_pass
