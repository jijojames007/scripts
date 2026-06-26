#!/bin/bash

while read -r ip; do
    [[ -z "$ip" ]] && continue
    country=$(curl -s "https://ipinfo.io/$ip/country")
    printf "%-45s %s\n" "$ip" "$country"
done < "$1"
