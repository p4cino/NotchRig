#!/usr/bin/env bash
# Shrinks the README screenshots in place. Needs `pngquant` and `oxipng` on the PATH
# (`brew install pngquant oxipng`).
#
# The screenshots are flat UI over a smooth gradient, so reducing them to 256 colors is almost
# invisible and makes them about eight times smaller. `--quality=85-98` makes pngquant keep a file
# unchanged, instead of degrading it, when it cannot reach that quality.
set -euo pipefail

FOLDER="${1:-docs/screenshots}"

for tool in pngquant oxipng; do
  command -v "$tool" >/dev/null || { echo "error: $tool is not installed" >&2; exit 1; }
done

shopt -s nullglob
files=("$FOLDER"/*.png)
[[ ${#files[@]} -gt 0 ]] || { echo "error: no PNG files in $FOLDER" >&2; exit 1; }

before=$(cat "${files[@]}" | wc -c)
for file in "${files[@]}"; do
  # Exit code 99 means that the quality could not be reached; the file is then left as it is.
  pngquant --quality=85-98 --speed 1 --force --ext .png -- "$file" || [[ $? -eq 99 ]]
  oxipng -o max --strip safe --quiet -- "$file"
done
after=$(cat "${files[@]}" | wc -c)

echo "${#files[@]} screenshots: $((before / 1024)) kB -> $((after / 1024)) kB"
