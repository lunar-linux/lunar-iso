# cleanup_devices - remove everything the test stacked on its own loop
# devices ($ACC_T/loops: "DEVICE FILE" lines), then detach them. Loop devices
# and device-mapper names that are not the test's are never touched.

t_rm_holders()
{
  local h name
  for h in /sys/class/block/"$1"/holders/*; do
    [ -e "$h" ] || continue
    h=${h##*/}
    t_rm_holders "$h"
    case $h in
      dm-*)
        name=$(cat /sys/class/block/"$h"/dm/name 2> /dev/null) &&
          timeout 20 dmsetup remove --retry "$name" ;;
      md*) timeout 20 /usr/sbin/mdadm --stop /dev/"$h" ;;
    esac
  done
}

t_cleanup_devices()
{
  local d f n p m link
  for m in $(awk '$2 ~ /^\/(tmp|work\/)/ && $1 ~ /^\/dev\// { print $2 }' /proc/mounts | sort -r); do
    timeout 20 umount "$m"
  done
  [ -f "$ACC_T/loops" ] || return 0
  while IFS=' ' read -r d f; do
    n=${d##*/}
    for p in /sys/class/block/"$n"p* /sys/class/block/"$n"; do
      [ -e "$p" ] && t_rm_holders "${p##*/}"
    done
  done < "$ACC_T/loops"
  # volumes wholly on a disk a test removed have no holder left
  for n in $(timeout 10 dmsetup ls 2> /dev/null | awk '!/^No devices/ { print $1 }'); do
    grep -qxF "$n" "$ACC_T/dm.before" && continue
    case $n in
      crypt[0-9]*|lunar*|data-*|my--vg*) timeout 20 dmsetup remove --retry "$n" ;;
    esac
  done
  while IFS=' ' read -r d f; do
    timeout 20 losetup -d "$d"
    rm -f "$f"
  done < "$ACC_T/loops"
  for link in /dev/lunar*/* /dev/data/* /dev/my-vg/*; do
    [ -L "$link" ] && [ ! -e "$link" ] && rm -f "$link"
  done
  rmdir /dev/lunar* /dev/data /dev/my-vg 2> /dev/null
  : > "$ACC_T/loops"
  : > "$ACC_T/disks"
  rm -f "$ACC_T"/trim/*
}
