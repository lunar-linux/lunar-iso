# Sourced by the guided layout tests (AC-25 and on).

t_LAYOUT_TITLE() { echo "Disk layout for $1"; }
t_e_layout() { t_expect menu --title "$(t_LAYOUT_TITLE "$1")" --answer "$2"; }
# passphrase and root size may be asked in either order
t_e_questions()
{ # LAYOUT [SIZE|none]
  case $1 in
    encrypted*)
      t_e_pw lunar123 --group q
      t_e_pw2 lunar123 --group q ;;
  esac
  if [[ $1 == *lvm && $2 != none ]]; then
    if [ -n "$2" ]; then
      t_expect input --text 'Size in GB (1-' --answer "$2" --group q
    else
      t_expect input --text 'Size in GB (1-' --group q
    fi
  fi
}
t_SUMMARY() { echo "Everything on $1 will be erased."; }
t_e_summary() { t_expect yesno --text "$(t_SUMMARY "$1")" --answer "$2"; }

# as the installer is when step P starts
t_fresh_installer()
{
  PARTITIONS=()
  ROOT='' BOOT='' SWAPFILE='' SWAPSIZE='' SWAP_ENABLED='' DONE_PARTITIONING='' STEP=3
  block_devices init
}

# record MNT - sets DEV, FS, FORMAT from the PARTITIONS record of MNT
t_record()
{
  local r mnt
  for r in "${PARTITIONS[@]}"; do
    IFS=: read -r DEV mnt FS _ <<< "$r"
    if [ "$mnt" = "$1" ]; then
      FORMAT=${r##*:}
      return 0
    fi
  done
  t_fail "no PARTITIONS record for $1: ${PARTITIONS[*]}"
}

# the partitions of DISK in disk order: "NODE<TAB>START<TAB>END<TAB>TYPE" (bytes)
t_partitions_of()
{
  sfdisk -J "$1" 2> /dev/null | python3 -c 'import json, sys
t = json.load(sys.stdin)["partitiontable"]
s = t.get("sectorsize", 512)
for p in sorted(t["partitions"], key=lambda p: p["start"]):
    print(p["node"], p["start"] * s, (p["start"] + p["size"]) * s, p["type"].upper(), sep="\t")'
}
