#!/usr/bin/env bash
# Runs compare-trees.php with the real backup code: later checks must read almost nothing,
# and must still notice every kind of difference.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
compare() { php "$repo/scripts/o2switch/compare-trees.php" "$work/cache" "$@" > "$work/out" 2>&1; }
reads() { grep -q "^$1 file(s), " "$work/out" || fail "expected $1 file(s) read: $(cat "$work/out")"; }

mkdir -p "$work/bin" "$work/old/comics/1" "$work/shared/quarantine"
printf '#!/bin/sh\necho "-- Dump completed"\n' > "$work/bin/mariadb-dump"
chmod +x "$work/bin/mariadb-dump"
export PATH="$work/bin:$PATH"
for i in 1 2 3 4 5; do head -c 200000 /dev/urandom > "$work/old/comics/1/comic $i.cbz"; done
printf x > "$work/old/comics/1/"$'odd\nname.jpg'
rsync -a "$work/old/" "$work/shared/uploads/"
backup() {
  # shellcheck disable=SC2016 # The quoted program is PHP.
  php -r 'require $argv[1]; backupPanelData($argv[2], "db", ["host" => "127.0.0.1"], false);' \
    "$repo/scripts/o2switch/panel-backup.php" "$work/shared"
  for snapshot in "$work"/shared/backups/2*; do :; done
}
backup; first=$snapshot
sleep 2 # Files changed in the last second are deliberately not remembered.

compare "$work/old" "$work/shared/uploads" --snapshot="$first/uploads" || fail "identical trees: $(cat "$work/out")"
grep -q 'files verified: 6 identical in 3 directories' "$work/out" || fail 'wrong count'
reads 18

# The next snapshot hard-links the first one, which changes ctime but not content.
sleep 1; backup
[ "$snapshot" != "$first" ] || fail 'no second snapshot'
compare "$work/old" "$work/shared/uploads" --snapshot="$snapshot/uploads" || fail "second snapshot: $(cat "$work/out")"
reads 0

# A file that has left every verified snapshot proves nothing, even if a new file gets its inode
# number, name, size and mtime. Filesystems do that at will, so the cache is edited to simulate it.
name='uploads/comics/1/comic 5.cbz'
fake="$work/shared/backups/20990101000000-aaaaaaaa"
gone=$(stat -c %i "$snapshot/$name"); touch -r "$snapshot/$name" "$work/stamp"
rm "$first/$name" "$snapshot/$name"
mkdir "$fake"; cp -al "$snapshot/uploads" "$fake/"
head -c 200000 /dev/urandom > "$fake/$name"; touch -r "$work/stamp" "$fake/$name"
sed -i "s/:$gone:/:$(stat -c %i "$fake/$name"):/" "$work/cache"
compare "$work/old" --snapshot="$fake/uploads" && fail 'a recycled inode was trusted'
reads 1
rm -r "$fake"
cp -p "$work/old/comics/1/comic 5.cbz" "$snapshot/$name"

# Same size and mtime, other content: rsync would miss this one.
file="$work/shared/uploads/comics/1/comic 3.cbz"
touch -r "$file" "$work/stamp"
printf 'damaged' | dd of="$file" conv=notrunc status=none
touch -r "$work/stamp" "$file"
[ -z "$(rsync -ain "$work/old/" "$work/shared/uploads/")" ] || fail 'the fixture must look unchanged to rsync'
compare "$work/old" "$work/shared/uploads" && fail 'changed content went unnoticed'
grep -q '^STOP: 1 file(s) differ' "$work/out" || fail 'changed content was not reported'
grep -q 'comic 3' "$work/out" && fail 'a file name was printed'
grep -qx 'comics/1/comic 3.cbz' "$work/cache.different" || fail 'the difference was not listed'
rsync -ac "$work/old/" "$work/shared/uploads/"

# The same outside the snapshots, for a file that has another hard link.
ln "$file" "$work/other-link"
sleep 2; compare "$work/old" "$work/shared/uploads" || fail 'a hard link is not a difference'
touch -r "$file" "$work/stamp"
printf 'damaged' | dd of="$file" conv=notrunc status=none
touch -r "$work/stamp" "$file"
compare "$work/old" "$work/shared/uploads" && fail 'changed content of a linked file went unnoticed'
rsync -ac "$work/old/" "$work/shared/uploads/"
compare "$work/old" "$work/shared/uploads" || fail 'the repaired copy must match'

# A symlink can be equal on both sides and still lead nowhere on one.
ln -s ../../outside "$work/old/link"; ln -s ../../outside "$work/shared/uploads/link"
compare "$work/old" "$work/shared/uploads" && fail 'a symlink was accepted'
rm "$work/old/link" "$work/shared/uploads/link"
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$snapshot/uploads/comics/1/comic 1.cbz"
  compare "$work/old" --snapshot="$snapshot/uploads" && fail 'an unreadable file was accepted'
fi

rm "$file"
compare "$work/old" "$work/shared/uploads" && fail 'a missing file went unnoticed'
compare "$work/shared/uploads" "$work/old" && fail 'an extra file went unnoticed'
mkdir "$work/empty-1" "$work/empty-2"
compare "$work/empty-1" "$work/empty-2" && fail 'two empty directories were verified'
compare "$work/old" "$work/nowhere" && fail 'a missing directory was accepted'
echo 'compare-trees: all checks passed'
