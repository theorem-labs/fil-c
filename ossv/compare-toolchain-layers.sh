#!/bin/bash
# OSSV-1385: compare two toolchain layers of ossv/make-toolchain-layer.sh, as the job compare of
# .github/workflows/ossv-toolchain-layer.yaml does:
#
#   ossv/compare-toolchain-layers.sh <a.tar.gz> <b.tar.gz>
#
# It exits 0 when the two files have the same SHA-256. Otherwise it prints the differences and exits 1:
#   - the entries that differ in their name, type, mode, owner, size, time or link target (tar's verbose list);
#   - the regular files of both whose SHA-256 differs;
#   - when neither differs, that the two differ only in the tar or gzip encoding.
# With GITHUB_STEP_SUMMARY set, it writes the same there. It extracts the tars into a new directory under
# ${RUNNER_TEMP:-${TMPDIR:-/tmp}}, which it removes.
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: ossv/compare-toolchain-layers.sh <a.tar.gz> <b.tar.gz>" >&2; exit 2; }
a=$1 b=$2
if [ ! -f "$a" ] || [ ! -f "$b" ]; then echo "compare-toolchain-layers.sh: $a and $b must be files" >&2; exit 2; fi
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
show_max=200

sum_a=$(sha256sum < "$a" | cut -d' ' -f1)
sum_b=$(sha256sum < "$b" | cut -d' ' -f1)
echo "a: $a ($(wc -c < "$a") bytes, sha256 $sum_a)"
echo "b: $b ($(wc -c < "$b") bytes, sha256 $sum_b)"
if [ "$sum_a" = "$sum_b" ]; then
    echo "the two layers are the same bytes: sha256 $sum_a" | tee -a "$summary"
    exit 0
fi

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/compare-layers.XXXXXX")
trap 'rm -rf -- "${work:?}"' EXIT
for x in a b; do
    file=$a
    [ "$x" = a ] || file=$b
    mkdir "$work/$x"
    # The verbose list, sorted by name: type and mode, owner, size, time, name and link target.
    tar -tvzf "$file" --numeric-owner --full-time | LC_ALL=C sort -k6 > "$work/$x.list"
    tar -xzf "$file" -C "$work/$x" --no-same-owner --no-same-permissions
    (cd "$work/$x" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum) > "$work/$x.sums"
done

LC_ALL=C diff -u --label a --label b "$work/a.list" "$work/b.list" | tail -n +3 | grep '^[-+]' \
    > "$work/list.diff" || true
# The files of both whose SHA-256 differs.
awk 'NR == FNR { s[$2] = $1; next } ($2 in s) && s[$2] != $1 { print $2 }' "$work/a.sums" "$work/b.sums" \
    > "$work/files.diff"
entries=$(wc -l < "$work/list.diff")
files=$(wc -l < "$work/files.diff")

{
    echo "the two layers differ: a sha256 $sum_a, b sha256 $sum_b"
    echo "$entries lines of tar's list differ (- a, + b), $files files of both have another SHA-256"
    if [ "$entries" -gt 0 ]; then
        echo
        echo "tar's list, the lines that differ (at most $show_max):"
        head -n "$show_max" "$work/list.diff"
    fi
    if [ "$files" -gt 0 ]; then
        echo
        echo "the files whose SHA-256 differs (at most $show_max):"
        head -n "$show_max" "$work/files.diff"
    fi
    if [ "$entries" -eq 0 ] && [ "$files" -eq 0 ]; then
        echo "the entries and the files are the same: the two differ only in the tar or gzip encoding"
    fi
} > "$work/report.txt"
cat "$work/report.txt"
{
    echo '### The two layers differ'
    echo
    echo '```'
    cat "$work/report.txt"
    echo '```'
} >> "$summary"
exit 1
