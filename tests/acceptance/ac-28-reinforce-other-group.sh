# AC-28: group name in guided layouts - the other group is unchanged
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart

other=$(t_mkdisk 300)
t_mkparts "$other" 200
t_vg_fixture lunar "${other}p1"
# a volume with a filesystem, and one that has a name the new group uses too
t_lv_fixture lunar keep 64M
t_lv_fixture lunar root 32M
t_ext4_fixture /dev/lunar/keep
t_mark_fs /dev/lunar/keep
printf 'old-root-4711' | dd of=/dev/lunar/root conv=notrunc,fsync status=none ||
  t_fail "harness: writing to lunar/root"

# one value of one object, without the padding of the LVM reports
t_field() # vgs|lvs|pvs FIELD OBJECT
{
  timeout 20 "$1" --noheadings --units b --nosuffix -o "$2" "$3" 2> /dev/null |
    sed 's/^ *//; s/ *$//'
}

declare -A before after
KEYS=()
t_take() # before|after
{
  local -n into=$1
  local f lv
  KEYS=()
  for f in vg_uuid vg_name vg_seqno vg_size vg_free; do
    KEYS+=("group $f")
    into["group $f"]=$(t_field vgs "$f" lunar)
  done
  KEYS+=("volumes of the group")
  into["volumes of the group"]=$(t_lvs_of lunar)
  for lv in keep root; do
    for f in lv_uuid lv_name lv_size devices; do
      KEYS+=("volume $lv $f")
      into["volume $lv $f"]=$(t_field lvs "$f" "lunar/$lv")
    done
    KEYS+=("volume $lv content")
    into["volume $lv content"]=$(t_checksum "/dev/lunar/$lv")
  done
  for f in pv_uuid pv_name vg_name pv_size pv_free; do
    KEYS+=("disk $f")
    into["disk $f"]=$(t_field pvs "$f" "${other}p1")
  done
}

t_take before
for k in "${KEYS[@]}"; do
  [ -n "${before[$k]}" ] || t_fail "harness: no value before the run for the $k"
done

D=$(t_mkdisk 10240)
t_fresh_installer
t_e_layout "$D" lvm
t_e_questions lvm
t_e_summary "$D" default
t_e_any
express_mkpart "$D" || t_fail "express_mkpart failed"
t_dialogs_done

t_take after
for k in "${KEYS[@]}"; do
  t_eq "the other group changed: $k" "${before[$k]}" "${after[$k]}"
done
t_check "the file in lunar/keep is gone" t_has_mark /dev/lunar/keep

t_vg_exists lunar1 || t_fail "there is no group lunar1"
mapfile -t new_pvs < <(t_field vgs pv_name lunar1)
(( ${#new_pvs[@]} > 0 )) || t_fail "lunar1 has no disk"
for p in "${new_pvs[@]}"; do
  [[ $p =~ ^"$D"(p[0-9]+)?$ ]] || t_fail "lunar1 is not only on $D: $p"
done
t_pass
