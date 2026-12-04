#!/bin/bash
# Read-only macOS endpoint triage. Author: Andres Taborga.
set -u
export LC_ALL=C

mode=${1---fixture}
if [[ $# -gt 1 || ( "$mode" != --fixture && "$mode" != --local && "$mode" != --gateway-ping ) ]]; then
    printf 'Usage: %s [--fixture | --local | --gateway-ping]\n' "$0" >&2
    exit 2
fi
if [[ "$mode" != --fixture && "$(uname -s)" != Darwin ]]; then
    printf 'Local collection requires macOS. Use --fixture for the offline demo.\n' >&2
    exit 2
fi
fixture_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/fixtures/macos"

collect() {
    local key=$1
    shift
    if [[ "$mode" == --fixture ]]; then
        cat -- "$fixture_dir/$key" 2>/dev/null
    else
        case "$key" in
            filevault|sip|gatekeeper) "$@" 2>&1 ;;
            *) "$@" 2>/dev/null ;;
        esac
    fi
}

display() {
    printf '%s: %s\n' "$1" "${2:-Unknown}"
}

security_state() {
    local key=$1 enabled=$2 disabled=$3 output rc=0
    shift 3
    output=$(collect "$key" "$@") || rc=$?
    # Only exact messages count. Keep a nonzero result visible to the operator.
    if [[ "$output" == "$disabled" ]]; then
        if (( rc == 0 )) || [[ "$key" == filevault && "$rc" == 1 ]]; then
            printf 'Disabled'
        elif (( rc < 126 )); then
            printf 'Disabled (reported, exit %s)' "$rc"
        else
            printf 'Unknown'
        fi
    elif [[ "$output" == "$enabled" && "$rc" == 0 ]]; then
        printf 'Enabled'
    elif [[ "$key" == filevault && ( "$rc" == 0 || "$rc" == 2 ) ]] &&
        [[ "$output" =~ ^(FileVault\ is\ (On|Off)\.$'\n')?(Encryption|Decryption)\ in\ progress(:\ [0-9]+(\.[0-9]+)?%)?\.?$ ]]; then
        printf 'Transition in progress'
    else
        printf 'Unknown'
    fi
}

display Mode "$mode"
os=$(collect os sw_vers -productVersion) || os=
display 'macOS version' "$os"

boot=$(collect boot sysctl -n kern.boottime) || boot=
now=$(collect now date +%s) || now=
boot=$(printf '%s\n' "$boot" | sed -nE 's/^\{ sec = ([0-9]+), usec = [0-9]+ \}.*/\1/p')
elapsed=
if [[ "$boot" =~ ^[0-9]{1,12}$ && "$now" =~ ^[0-9]{1,12}$ ]]; then
    seconds=$((10#$now - 10#$boot))
    if (( seconds >= 0 )); then
        elapsed=$(printf '%sd %sh %sm' "$((seconds / 86400))" "$((seconds / 3600 % 24))" "$((seconds / 60 % 60))")
    fi
fi
display Uptime "$elapsed"

disk=$(collect disk df -k /) || disk=
display 'Root filesystem' "$(printf '%s\n' "$disk" | awk '
    NR == 2 && $2 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+%$/ {
        printf "%s KiB available of %s KiB (%s used)", $4, $2, $5
    }')"

display FileVault "$(security_state filevault 'FileVault is On.' 'FileVault is Off.' fdesetup status)"
display SIP "$(security_state sip 'System Integrity Protection status: enabled.' \
    'System Integrity Protection status: disabled.' csrutil status)"
display Gatekeeper "$(security_state gatekeeper 'assessments enabled' 'assessments disabled' spctl --status)"
mdm=$(collect mdm profiles status -type enrollment) || mdm=
display 'MDM enrollment' "$(printf '%s\n' "$mdm" | awk '
    /^MDM enrollment: Yes( \(User Approved\))?$/ { print "Enrolled"; exit }
    /^MDM enrollment: No$/ { print "Unenrolled"; exit }')"

route_data=$(collect route route -n get default) || route_data=
interface=$(printf '%s\n' "$route_data" | awk '$1 == "interface:" {print $2; exit}')
gateway=$(printf '%s\n' "$route_data" | awk '$1 == "gateway:" {print $2; exit}')
display 'Default IPv4 interface' "$interface"
dns=$(collect dns scutil --dns) || dns=
display 'Configured DNS resolvers' "$(printf '%s\n' "$dns" |
    awk '$1 ~ /^nameserver\[[0-9]+\]$/ && !seen[$3]++ {printf "%s%s", separator, $3; separator = ", "}')"
latency='Skipped (opt-in probe)'
if [[ "$mode" != --local ]]; then
    latency='Unknown (no IPv4 gateway)'
    if [[ "$gateway" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
        # macOS ping can exit nonzero when every probe fails. Parse only a valid summary.
        ping_output=$(collect ping ping -n -c 2 -W 1000 "$gateway") || :
        latency=$(printf '%s\n' "$ping_output" | awk -F '= *' '
            /^round-trip min\/avg\/max\/stddev = / {
                split($2, rtt, "/")
                if (rtt[2] ~ /^[0-9]+(\.[0-9]+)?$/) print rtt[2] " ms average"
            }')
        latency=${latency:-Unknown (no RTT summary)}
    fi
fi
display 'IPv4 gateway latency' "$latency"

processes=$(collect processes ps -A -r -o pcpu= -o pmem= -o comm=) || processes=
printf 'Top processes by CPU (CPU%%, MEM%%, command)\n'
rows=$(printf '%s\n' "$processes" | awk '
    $1 ~ /^[0-9]+(\.[0-9]+)?$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ && NF >= 3 {
        cpu = $1; mem = $2
        sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+/, "")
        printf "  %s%% %s%% %s\n", cpu, mem, $0
        if (++count == 5) exit
    }')
printf '%s\n' "${rows:-  Unknown}"
