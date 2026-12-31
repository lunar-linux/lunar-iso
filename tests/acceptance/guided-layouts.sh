# AC-25, one firmware per file (each LUKS format takes about 10 s)
. "$TESTLIB/guided.sh"
t_need express_mkpart

W_MIB=1048576

t_size_near_1024() { # WHAT BYTES
  (( $2 >= 1000000000 && $2 <= 1076 * W_MIB )) || t_fail "$1 is not 1024 MB: $2 bytes"
}

t_guided() # LAYOUT bios|uefi
{
  local layout=$1 fw=$2 tag="$1/$2" D parts BOOTFS boot rest root swap n p start end type
  t_teardown
  D=$(t_mkdisk 10240)
  t_$fw
  t_meminfo 2000000
  t_fresh_installer

  t_e_layout "$D" "$layout"
  t_e_questions "$layout"
  t_e_summary "$D" default
  t_e_any
  express_mkpart "$D" || t_fail "$tag: express_mkpart failed"
  t_dialogs_done
  t_insecure_passwords

  mapfile -t parts < <(t_partitions_of "$D")
  n=0
  if [ "$fw" = bios ]; then
    BOOTFS=ext4
    IFS=$'\t' read -r p start end type <<< "${parts[0]}"
    t_eq "$tag: type of the first partition" 21686148-6449-6E6F-744E-656564454649 "$type"
    (( end - start >= 900000 && end - start <= W_MIB + 100000 )) ||
      t_fail "$tag: the BIOS boot partition is not 1 MB: $((end - start)) bytes"
    n=1
  else
    BOOTFS=vfat
  fi
  IFS=$'\t' read -r boot start end type <<< "${parts[n]}"
  (( end >= 511000000 && end <= 538000000 )) || t_fail "$tag: /boot does not end at 512 MB but at $end"
  rest=$(( ${#parts[@]} - n - 1 ))

  t_record /boot
  t_eq "$tag: /boot device" "$boot" "$DEV"
  t_eq "$tag: /boot filesystem" "$BOOTFS" "$FS"
  t_eq "$tag: /boot format" yes "$FORMAT"
  t_eq "$tag: BOOT" "$boot" "$BOOT"
  t_eq "$tag: STEP" 6 "$STEP"
  IFS=$'\t' read -r p start end type <<< "${parts[n + 1]}"

  case $layout in
    standard)
      t_eq "$tag: partitions after /boot" 2 "$rest"
      root=$p
      IFS=$'\t' read -r swap start end type <<< "${parts[n + 2]}"
      t_size_near_1024 "$tag: the swap partition" $((end - start))
      t_record swap
      t_eq "$tag: swap device" "$swap" "$DEV"
      t_eq "$tag: swap filesystem" swap "$FS"
      t_eq "$tag: swap format" yes "$FORMAT"
      t_eq "$tag: records" 3 "${#PARTITIONS[@]}"
      t_eq "$tag: SWAPFILE" "" "$SWAPFILE"
      ;;
    encrypted)
      t_eq "$tag: partitions after /boot" 1 "$rest"
      t_check "$tag: $p is not LUKS2" t_is_luks2 "$p"
      t_eq "$tag: device below crypt0" "$p" "$(t_crypt_dev crypt0)"
      (( end >= 10238 * W_MIB )) || t_fail "$tag: the LUKS partition does not reach the end of the disk"
      root=/dev/mapper/crypt0
      t_eq "$tag: records" 2 "${#PARTITIONS[@]}"
      t_eq "$tag: SWAPFILE" /swapfile "$SWAPFILE"
      t_eq "$tag: SWAPSIZE" 1024 "$SWAPSIZE"
      ;;
    lvm | encrypted-lvm)
      t_eq "$tag: partitions after /boot" 1 "$rest"
      # all remaining space: GPT and alignment need less than 2 MiB at the end
      (( end >= 10238 * W_MIB )) ||
        t_fail "$tag: the last partition does not reach the end of the disk: ends at $end"
      if [ "$layout" = lvm ]; then
        t_eq "$tag: disks of group lunar" "$p " "$(t_pvs_of lunar)"
        t_no_crypt || t_fail "$tag: a LUKS device is open"
      else
        t_check "$tag: $p is not LUKS2" t_is_luks2 "$p"
        t_eq "$tag: device below crypt0" "$p" "$(t_crypt_dev crypt0)"
        t_eq "$tag: disks of group lunar" "/dev/mapper/crypt0 " "$(t_pvs_of lunar)"
      fi
      t_eq "$tag: volumes" "root swap " "$(t_lvs_of lunar)"
      t_eq "$tag: free space in the group" 0 "$(t_vg_free_bytes lunar)"
      t_eq "$tag: size of the swap volume" 1073741824 "$(t_lv_bytes lunar/swap)"
      root=/dev/lunar/root
      t_record swap
      t_eq "$tag: swap device" /dev/lunar/swap "$DEV"
      t_eq "$tag: swap filesystem" swap "$FS"
      t_eq "$tag: swap format" yes "$FORMAT"
      t_eq "$tag: records" 3 "${#PARTITIONS[@]}"
      t_eq "$tag: SWAPFILE" "" "$SWAPFILE"
      ;;
  esac
  t_record /
  t_eq "$tag: / device" "$root" "$DEV"
  t_eq "$tag: / filesystem" ext4 "$FS"
  t_eq "$tag: / format" yes "$FORMAT"
  t_eq "$tag: ROOT" "$root" "$ROOT"
  t_new_dialogs
}

for layout in standard encrypted lvm encrypted-lvm; do
  ( t_guided "$layout" "$FIRMWARE" ) || exit 1
done
