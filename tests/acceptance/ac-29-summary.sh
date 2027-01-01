# AC-29: guided summary
. "${TESTLIB:?}/lib.sh"
. "$TESTLIB/guided.sh"
t_need express_mkpart

t_meminfo 8000000
D=$(t_mkdisk 244198)
W_OLD='Old data is not overwritten: parts of it can stay readable until new data replaces it.'
W_FORGET='If you forget the passphrase, your data cannot be recovered.'

# summary LAYOUT [SIZE] - the summary of LAYOUT, answered No
t_summary()
{
  t_fresh_installer
  t_e_layout "$D" "$1"
  t_e_questions "$1" "$2"
  t_e_summary "$D" no
  express_mkpart "$D"
  t_dialogs_done
  W_TEXT=$(t_dlog get text yesno "$(t_SUMMARY "$D")")
  W_NTEXT=$(t_dlog get ntext yesno "$(t_SUMMARY "$D")")
  t_eq "$1: the summary defaults to Yes" 0 "$(t_dlog get defaultno yesno "$(t_SUMMARY "$D")")"
  [[ $W_NTEXT == "$(t_SUMMARY "$D")"* ]] || t_fail "$1: the summary does not begin '$(t_SUMMARY "$D")': $W_NTEXT"
  t_new_dialogs
}

# items LAYOUT ENCRYPTED(yes|no) - one line each for /boot, root and swap
t_items()
{
  python3 - "$2" "$W_TEXT" << 'PY' || t_fail "$1: $(cat "$ACC_T/why"); summary: $W_NTEXT"
import os, re, sys
encrypted = sys.argv[1] == 'yes'
def bad(why):
    open(os.environ['ACC_T'] + '/why', 'w').write(why)
    sys.exit(1)
text = re.sub(r'\\Z.', '', sys.argv[2].replace('\\n', '\n'))
lines = [l for l in text.split('\n')
         if re.search(r'\d(\.\d)? ?(GB|MB)', l) and 'stays free' not in l and 'will be erased' not in l]
# one line each for /boot, root and swap; other lines are left alone
boot = [l for l in lines if '/boot' in l]
root = [l for l in lines
        if '/boot' not in l and 'ext4' in l and re.search(r'root|(^|\s)/(\s|[,:(]|$)', l)]
swap = [l for l in lines if '/boot' not in l and 'ext4' not in l and re.search(r'\bswap\b', l)]
for name, found in (('/boot', boot), ('root', root), ('swap', swap)):
    if len(found) != 1:
        bad('expected one line with a size for %s, got %r in %r' % (name, found, lines))
if 'ext4' not in boot[0]:
    bad('filesystems missing: %r' % lines)
if not re.search(r'\b111(\.0)? GB', root[0]):
    bad('root is not listed with 111 GB: %r' % root[0])
# /boot ends at 512 MB; swap is 16128 MB (MemTotal 8000000 kB). One GB is
# 1024 MB, rounded either way; /boot may also be given in MB.
def sizes(line):
    return re.findall(r'(?<![\w.])(\d+(?:\.\d+)?) ?(GB|MB)\b', line)
def size_is(line, gb, mb):
    found = sizes(line)
    if len(found) != 1:
        return False
    n, unit = found[0]
    lo, hi = gb if unit == 'GB' else mb
    return lo <= float(n) <= hi
if not size_is(boot[0], (0.5, 0.5), (498, 538)):
    bad('/boot is not listed with 0.5 GB: %r' % boot[0])
if not size_is(swap[0], (15.7, 15.8), (16128, 16128)):
    bad('swap is not listed with 15.8 GB (16128 MB): %r' % swap[0])
if 'encrypted' in boot[0].replace('not encrypted', ''):
    bad('/boot is marked encrypted')
for l in root + swap:
    if ('encrypted' in l) != encrypted:
        bad('wrong encryption mark: %r' % l)
PY
}

t_free_line()
{
  local n
  n=$(grep -oE '[0-9]+\.[0-9] GB stays free in volume group lunar for more volumes \(step G\)\.' <<< "$W_NTEXT" | cut -d' ' -f1)
  [ -n "$n" ] || t_fail "$1: the line about the free space is missing: $W_NTEXT"
  awk -v n="$n" 'BEGIN { exit !(n >= 110.5 && n <= 112.0) }' || t_fail "$1: $n GB stays free, expected about 111.0"
}

t_summary encrypted-lvm
t_items encrypted-lvm yes
t_free_line encrypted-lvm
[[ $W_NTEXT == *"$W_OLD $W_FORGET" ]] || t_fail "encrypted-lvm: the summary does not end '$W_OLD $W_FORGET': $W_NTEXT"

t_summary encrypted
[[ $W_NTEXT == *"$W_OLD $W_FORGET" ]] || t_fail "encrypted: the summary does not end '$W_OLD $W_FORGET': $W_NTEXT"

t_summary lvm
t_items lvm no
t_free_line lvm
[[ $W_NTEXT != *encrypted* ]] || t_fail "lvm: the summary says 'encrypted': $W_NTEXT"
[[ $W_NTEXT != *"$W_FORGET"* ]] || t_fail "lvm: the summary speaks of a passphrase"
[[ $W_NTEXT != *"$W_OLD"* ]] || t_fail "lvm: the summary speaks of old data"

t_summary lvm 222
[[ $W_NTEXT != *'stays free'* ]] || t_fail "nothing is left, but the summary says: $W_NTEXT"
t_pass
