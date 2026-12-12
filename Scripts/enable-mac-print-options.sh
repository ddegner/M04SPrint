#!/bin/bash
set -euo pipefail

queue=${1:-Phomemo_M04S}
script_directory=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
option_description="$script_directory/M04SJobOptions.ppd"
app_address=ipp://127.0.0.1:8631/ipp/print

case "$queue" in
    ''|*[!A-Za-z0-9_.-]*)
        printf '%s\n' 'Use the CUPS queue name from lpstat -v.' >&2
        exit 1
        ;;
esac

device=$(/usr/bin/lpstat -v "$queue")
if [[ "${device##* }" != "$app_address" ]]; then
    printf '%s\n' 'Choose the queue connected to the local M04S Print app.' >&2
    exit 1
fi

pending=$(/usr/bin/lpstat -W not-completed -o "$queue")
if [[ -n "$pending" ]]; then
    printf '%s\n' 'Finish the pending M04S jobs before updating the queue.' >&2
    exit 1
fi

scratch=$(/usr/bin/mktemp -d /private/tmp/m04s-print-options.XXXXXXXX)
trap '/bin/rm -f "$scratch/capabilities.test" "$scratch/queue.ppd"; /bin/rmdir "$scratch"' EXIT
read -r -a job_options <<< "$(/usr/bin/sed -n 's/^\*OpenUI \*\(m04s-[a-z-]*\)\/.*/\1/p' "$option_description" | /usr/bin/paste -sd ' ' -)"

{
    cat <<'TEST'
{
    NAME "Check the M04S Print app's job options"
    OPERATION Get-Printer-Attributes
    GROUP operation-attributes-tag
    ATTR charset attributes-charset utf-8
    ATTR language attributes-natural-language en
    ATTR uri printer-uri $uri
TEST
    requested=(cups-version)
    for option in "${job_options[@]}"; do
        requested+=("$option-supported")
    done
    printf '    ATTR keyword requested-attributes %s\n' "$(IFS=,; printf '%s' "${requested[*]}")"
    printf '    STATUS successful-ok\n'
    for attribute in "${requested[@]}"; do
        printf '    EXPECT %s\n' "$attribute"
    done
    printf '}\n'
} > "$scratch/capabilities.test"
/usr/bin/ipptool -q "$app_address" "$scratch/capabilities.test"

/usr/bin/awk '
    $0 == "*% M04S job options begin" { skip = 1; next }
    $0 == "*% M04S job options end" { skip = 0; next }
    !skip { print }
    END { if (skip) exit 1 }
' "/private/etc/cups/ppd/$queue.ppd" > "$scratch/queue.ppd"
/bin/cat "$option_description" >> "$scratch/queue.ppd"
/usr/bin/cupstestppd -q -W translations "$scratch/queue.ppd"

defaults=()
for option in "${job_options[@]}"; do
    value=$(/usr/bin/awk -v key="*Default$option:" '$1 == key { print $2 }' "$option_description")
    defaults+=(-o "$option-default=$value")
done
/usr/sbin/lpadmin -p "$queue" -P "$scratch/queue.ppd" -o fit-to-page-default=true "${defaults[@]}"
printf '%s\n' 'M04S controls are available in the macOS Print dialog.'
