#!/usr/bin/env bash
# Unity Build Automation: rebuild split assets in the temporary checkout only.
set -euo pipefail
cd "$(dirname "$0")"
project='Pipa-Verse/PipaVerse-Unity63'
manifest='ARQUIVOS_GRANDES_PARTES.txt'
scene="$project/Assets/PipaVerse/Cenas/ReeloCity.unity"
[[ -s "$manifest" && -d "$project/Assets" ]] || { echo 'Projeto ou manifesto ausente' >&2; exit 1; }
restored=0
while IFS=$'\t' read -r path count digest || [[ -n "$path" ]]; do
    path=${path#$'\xef\xbb\xbf'}
    [[ "$path" == "$project/"* ]] || continue
    digest=${digest%$'\r'}
    [[ "$path" != *'/../'* && "$count" =~ ^[1-9][0-9]*$ && "$digest" =~ ^[a-fA-F0-9]{32}$ ]] || exit 1
    if [[ -f "$path.parte000" ]]; then
        parts=()
        for ((i=0; i<count; ++i)); do
            printf -v part '%s.parte%03d' "$path" "$i"
            [[ -s "$part" ]] || { echo "Parte ausente: $part" >&2; exit 1; }
            parts+=("$part")
        done
        temp=$(mktemp "$path.XXXXXX")
        cat -- "${parts[@]}" > "$temp"
        if ! printf '%s  %s\n' "$digest" "$temp" | md5sum -c -; then
            rm -f -- "$temp"
            exit 1
        fi
        mv -f -- "$temp" "$path"
        rm -- "${parts[@]}"
    else
        printf '%s  %s\n' "$digest" "$path" | md5sum -c -
    fi
    ((restored+=1))
done < "$manifest"
[[ -s "$scene" && "$restored" -gt 0 ]] || { echo 'ReeloCity ausente ou manifesto vazio' >&2; exit 1; }
echo "Arquivos verificados: $restored"
