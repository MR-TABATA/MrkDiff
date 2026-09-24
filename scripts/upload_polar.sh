#!/bin/sh
# Upload a DMG to the Polar downloadable benefit attached to the product.
# Existing files remain available in Polar but are archived from the benefit.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/release.conf"

FILE="${1:-}"
VERSION="${2:-}"
[ -f "$FILE" ] || { echo "DMG not found: $FILE" >&2; exit 2; }
[ -n "$VERSION" ] || { echo "usage: $0 <dmg> <version>" >&2; exit 2; }
[ -n "${POLAR_ACCESS_TOKEN:-}" ] || {
    echo "POLAR_ACCESS_TOKEN is not set" >&2
    exit 2
}

API="https://api.polar.sh/v1"
AUTH="Authorization: Bearer $POLAR_ACCESS_TOKEN"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

api() {
    method="$1"; url="$2"; data="${3:-}"
    if [ -n "$data" ]; then
        curl --fail-with-body --silent --show-error -X "$method" \
            -H "$AUTH" -H 'Content-Type: application/json' -H 'Accept: application/json' \
            --data-binary "$data" "$url"
    else
        curl --fail-with-body --silent --show-error -X "$method" \
            -H "$AUTH" -H 'Accept: application/json' "$url"
    fi
}

product="$(api GET "$API/products/$POLAR_PRODUCT_ID")"
benefit_id="$(printf '%s' "$product" | jq -r '[.benefits[]? | select(.type == "downloadables") | .id] | if length == 1 then .[0] else empty end')"
[ -n "$benefit_id" ] || {
    echo "The Polar product must have exactly one File Downloads benefit." >&2
    exit 1
}

benefit="$(api GET "$API/benefits/$benefit_id")"
size="$(stat -f '%z' "$FILE")"
last_byte=$((size - 1))
sha256_base64="$(openssl dgst -sha256 -binary "$FILE" | base64 | tr -d '\n')"
name="$(basename "$FILE")"

create_payload="$(jq -cn \
    --arg organization_id "$POLAR_ORGANIZATION_ID" \
    --arg name "$name" --arg version "$VERSION" \
    --arg checksum "$sha256_base64" --argjson size "$size" --argjson last "$last_byte" \
    '{organization_id:$organization_id,name:$name,mime_type:"application/x-apple-diskimage",size:$size,checksum_sha256_base64:$checksum,service:"downloadable",version:$version,upload:{parts:[{number:1,chunk_start:0,chunk_end:$last,checksum_sha256_base64:$checksum}]}}')"
created="$(api POST "$API/files/" "$create_payload")"
file_id="$(printf '%s' "$created" | jq -er '.id')"
upload_id="$(printf '%s' "$created" | jq -er '.upload.id')"
upload_path="$(printf '%s' "$created" | jq -er '.upload.path')"
upload_url="$(printf '%s' "$created" | jq -er '.upload.parts[0].url')"

# Polar supplies the exact S3 headers to use. Convert them into a curl config so
# header values are not evaluated by the shell.
printf '%s' "$created" | jq -r '.upload.parts[0].headers // {} | to_entries[] | "header = " + ((.key + ": " + .value) | @json)' > "$TMP/curl.conf"
curl --fail-with-body --silent --show-error -X PUT \
    --config "$TMP/curl.conf" --data-binary "@$FILE" -D "$TMP/headers" "$upload_url" >/dev/null
etag="$(awk 'BEGIN{IGNORECASE=1} /^etag:/{gsub(/\r/,""); gsub(/^etag:[[:space:]]*/,""); gsub(/\"/,""); print; exit}' "$TMP/headers")"
[ -n "$etag" ] || { echo "S3 upload did not return an ETag" >&2; exit 1; }

complete_payload="$(jq -cn --arg id "$upload_id" --arg path "$upload_path" \
    --arg etag "$etag" --arg checksum "$sha256_base64" \
    '{id:$id,path:$path,parts:[{number:1,checksum_etag:$etag,checksum_sha256_base64:$checksum}]}')"
api POST "$API/files/$file_id/uploaded" "$complete_payload" >/dev/null

old_files="$(printf '%s' "$benefit" | jq -c '.properties.files // []')"
all_files="$(printf '%s' "$old_files" | jq -c --arg id "$file_id" '[$id] + map(select(. != $id))')"
archived="$(printf '%s' "$old_files" | jq -c 'map({key:.,value:true}) | from_entries')"
benefit_payload="$(jq -cn --argjson files "$all_files" --argjson archived "$archived" \
    '{type:"downloadables",properties:{files:$files,archived:$archived}}')"
api PATCH "$API/benefits/$benefit_id" "$benefit_payload" >/dev/null

echo "Uploaded $name to Polar and made it the current download."
