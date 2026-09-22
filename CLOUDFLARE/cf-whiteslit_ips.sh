#!/bin/bash
set -euo pipefail

# --- Token ---
if [ -z "${CLOUDFLARE_API_TOKEN:-}" ]; then
  read -rsp "Enter Cloudflare API Token: " CLOUDFLARE_API_TOKEN
  echo
fi

# --- IP file ---
read -rp "Path to IP list file [./ips.txt]: " IP_FILE
IP_FILE="${IP_FILE:-./ips.txt}"

if [ ! -f "$IP_FILE" ]; then
  echo "File not found: $IP_FILE"
  exit 1
fi

if [ ! -s "$IP_FILE" ]; then
  echo "File is empty: $IP_FILE"
  exit 1
fi

ip_count=$(grep -cve '^\s*$' "$IP_FILE")
echo "Found $ip_count IP(s) in $IP_FILE"

# --- Action / mode ---
echo "Select action:"
echo "  1) allow (whitelist)"
echo "  2) block"
echo "  3) challenge (legacy CAPTCHA)"
echo "  4) js_challenge"
echo "  5) managed_challenge"
read -rp "Choice [1-5]: " action_choice

case "$action_choice" in
  1) MODE="whitelist" ;;
  2) MODE="block" ;;
  3) MODE="challenge" ;;
  4) MODE="js_challenge" ;;
  5) MODE="managed_challenge" ;;
  *) echo "Invalid choice"; exit 1 ;;
esac

# --- Notes label ---
read -rp "Notes/label for these rules [WPU]: " NOTES
NOTES="${NOTES:-WPU}"

# --- Account scope ---
read -rp "Apply to a single account ID, or type 'all' to loop every account this token can see: " ACCOUNT_INPUT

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

# --- Confirmation ---
acct_count=$(echo "$ACCOUNT_IDS" | wc -w)
total_calls=$((ip_count * acct_count))

echo
echo "===== Summary ====="
echo "Action:      $MODE"
echo "Notes label: $NOTES"
echo "IPs:         $ip_count (from $IP_FILE)"
echo "Accounts:    $acct_count"
for id in $ACCOUNT_IDS; do
  echo "  - ${ACCOUNT_NAMES[$id]:-unknown} ($id)"
done
echo "Total rules to create: $total_calls"
echo "===================="
echo

read -rp "Proceed? [y/N]: " confirm
confirm="${confirm:-N}"

if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
  echo "Aborted."
  exit 0
fi

# --- Apply rules ---
for ACCOUNT_ID in $ACCOUNT_IDS; do
  acct_name="${ACCOUNT_NAMES[$ACCOUNT_ID]:-unknown}"
  echo "=== Account: $acct_name ($ACCOUNT_ID) ==="
  while IFS= read -r ip; do
    [ -z "$ip" ] && continue

    response=$(curl -s -X POST "https://api.cloudflare.com/client/v4/accounts/${ACCOUNT_ID}/firewall/access_rules/rules" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json" \
      --data "{\"mode\":\"${MODE}\",\"configuration\":{\"target\":\"ip\",\"value\":\"${ip}\"},\"notes\":\"${NOTES}\"}")

    success=$(echo "$response" | jq -r '.success')
    if [ "$success" == "true" ]; then
      echo "  OK   [$acct_name] $ip -> $(echo "$response" | jq -r '.result.id')"
    else
      echo "  FAIL [$acct_name] $ip -> $(echo "$response" | jq -c '.errors')"
    fi

    sleep 0.3
  done < "$IP_FILE"
done
