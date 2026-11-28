#!/usr/bin/env bash
# build.sh [OUT]: assemble the GitHub Pages site in OUT (default _site).
#
# Bundles every variant of web/variants.json with the Go runner into
# OUT/v/<id>/shadertoy.glsl (plus shadertoy_bufferA.glsl for multipass
# shaders), writes OUT/variants.json with a "buffer" flag per variant and
# copies the player. Thumbnails are added afterwards by thumbs.mjs.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
out=$(realpath -m "${1:-_site}")
cd "$root"

rm -rf "$out"
mkdir -p "$out/v"
go build -o "$out/.runner" .

manifest='[]'
count=$(jq length web/variants.json)
for ((i = 0; i < count; i++)); do
	variant=$(jq -c ".[$i]" web/variants.json)
	id=$(jq -r .id <<<"$variant")
	shader=$(jq -r '.shader // "main"' <<<"$variant")
	args=()
	while IFS= read -r define; do
		args+=(-D "$define")
	done < <(jq -r '.defines[]' <<<"$variant")

	mkdir -p "$out/v/$id"
	"$out/.runner" -shader "shaders/$shader.glsl" -bundle "$out/v/$id/shadertoy.glsl" "${args[@]}"
	buffer=false
	[[ -f "$out/v/$id/shadertoy_bufferA.glsl" ]] && buffer=true
	manifest=$(jq --argjson v "$variant" --argjson b "$buffer" '. + [$v + {buffer: $b}]' <<<"$manifest")
done

rm "$out/.runner"
cp web/index.html web/player.js web/style.css "$out/"
jq . <<<"$manifest" >"$out/variants.json"
echo "site in $out ($count variants)"
