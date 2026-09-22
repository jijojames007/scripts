#!/bin/bash
set -euo pipefail

# --- Token ---
if [ -z "${CLOUDFLARE_API_TOKEN:-}" ]; then
  read -rsp "Enter Cloudflare API Token: " CLOUDFLARE_API_TOKEN
  echo
fi

# --- Account scope ---
read -rp "Check a single account ID, or type 'all' to loop every account this token can see: " ACCOUNT_INPUT

declare -A ACCOUNT_NAMES

if [ "$ACCOUNT_INPUT" == "all" ]; then
  accounts_json=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts?per_page=50" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: application/json")

  ACCOUNT_IDS=$(echo "$accounts_json" | jq -r '.result[].id')

  if [ -z "$ACCOUNT_IDS" ]; then
    echo "No accounts returned — check token scope/IP filtering."
    exit 1
  fi

  while IFS=$'\t' read -r id name; do
    ACCOUNT_NAMES["$id"]="$name"
  done < <(echo "$accounts_json" | jq -r '.result[] | [.id, .name] | @tsv')
else
  ACCOUNT_IDS="$ACCOUNT_INPUT"
  name=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts/${ACCOUNT_INPUT}" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: application/json" | jq -r '.result.name // "unknown"')
  ACCOUNT_NAMES["$ACCOUNT_INPUT"]="$name"
fi

# --- Output file ---
OUT_FILE="no_2fa_users_$(date +%Y%m%d_%H%M%S).csv"
echo "account_name,account_id,email,status,roles" > "$OUT_FILE"

echo
echo "Scanning members across $(echo "$ACCOUNT_IDS" | wc -w) account(s)..."
echo

total_flagged=0

for ACCOUNT_ID in $ACCOUNT_IDS; do
  acct_name="${ACCOUNT_NAMES[$ACCOUNT_ID]:-unknown}"

  page=1
  while : ; do
    members_json=$(curl -s -X GET "https://api.cloudflare.com/client/v4/accounts/${ACCOUNT_ID}/members?page=${page}&per_page=50" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json")

    success=$(echo "$members_json" | jq -r '.success')
    if [ "$success" != "true" ]; then
      echo "  [$acct_name] FAILED to fetch members: $(echo "$members_json" | jq -c '.errors')"
      break
    fi

    result_count=$(echo "$members_json" | jq '.result | length')
    [ "$result_count" -eq 0 ] && break

    while IFS=$'\t' read -r email tfa status roles; do
      if [ "$tfa" == "false" ]; then
        echo "  [NO 2FA] $email ($status) — $acct_name — roles: $roles"
        echo "\"$acct_name\",\"$ACCOUNT_ID\",\"$email\",\"$status\",\"$roles\"" >> "$OUT_FILE"
        total_flagged=$((total_flagged + 1))
      fi
    done < <(echo "$members_json" | jq -r '.result[] | [.user.email, .user.two_factor_authentication_enabled, .status, ([.roles[].name] | join("|"))] | @tsv')

    total_pages=$(echo "$members_json" | jq -r '.result_info.total_pages // 1')
    [ "$page" -ge "$total_pages" ] && break
    page=$((page + 1))
  done
done

echo
echo "Done. $total_flagged user(s) without 2FA found."
echo "Full list saved to: $OUT_FILE"

