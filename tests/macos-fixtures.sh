#!/bin/bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cp "$root/macos-vip-endpoint-triage.sh" "$scratch/"
cp -R "$root/fixtures" "$scratch/"

checks=0
expect() {
    if ! printf '%s\n' "$report" | grep -Fxq -- "$1"; then
        printf 'Expected line: %s\n%s\n' "$1" "$report" >&2
        exit 1
    fi
    checks=$((checks + 1))
}

run_report() {
    report=$(bash "$scratch/macos-vip-endpoint-triage.sh" --fixture)
}

run_report
expect 'Uptime: 1d 2h 1m'
expect 'Root filesystem: 800 KiB available of 1000 KiB (20% used)'
expect 'FileVault: Enabled'
expect 'SIP: Enabled'
expect 'Gatekeeper: Enabled'
expect 'MDM enrollment: Enrolled'
expect 'Default IPv4 interface: en0'
expect 'Configured DNS resolvers: 192.0.2.53'
expect 'IPv4 gateway latency: 2.250 ms average'
expect '  25.0% 2.0% /Applications/Sample App.app/Contents/MacOS/Sample App'

fixture="$scratch/fixtures/macos"
printf '100%% packet loss\n' > "$fixture/ping"
printf 'profiles: permission denied\n' > "$fixture/mdm"
printf 'System Integrity Protection status: enabled (Custom Configuration).\n' > "$fixture/sip"
printf 'FileVault is Off.\nEncryption in progress: 20%%\n' > "$fixture/filevault"
printf 'assessments disabled\n' > "$fixture/gatekeeper"
printf 'bad data\n' > "$fixture/boot"
printf 'malformed disk data\n' > "$fixture/disk"
rm "$fixture/processes"
run_report
expect 'IPv4 gateway latency: Unknown (no RTT summary)'
expect 'MDM enrollment: Unknown'
expect 'SIP: Unknown'
expect 'FileVault: Transition in progress'
expect 'Gatekeeper: Disabled'
expect 'Uptime: Unknown'
expect 'Root filesystem: Unknown'
expect '  Unknown'

printf 'Enrolled via DEP: Yes\nMDM enrollment: No\n' > "$fixture/mdm"
printf 'interface: utun0\n' > "$fixture/route"
printf 'FileVault is Off.\n' > "$fixture/filevault"
printf 'System Integrity Protection status: disabled.\n' > "$fixture/sip"
rm "$fixture/gatekeeper"
run_report
expect 'IPv4 gateway latency: Unknown (no IPv4 gateway)'
expect 'MDM enrollment: Unenrolled'
expect 'FileVault: Disabled'
expect 'SIP: Disabled'
expect 'Gatekeeper: Unknown'
# Exercise the real collection path with local substitutes for every OS command.
mkdir "$scratch/bin"
cat > "$scratch/bin/stub" <<'STUB'
#!/bin/bash
case "${0##*/}" in
    uname) echo Darwin; exit 0 ;;
    spctl) diagnostic='assessments disabled' ;;
    csrutil) diagnostic='System Integrity Protection status: disabled.' ;;
    fdesetup) diagnostic='FileVault is Off.' ;;
    *) exit 1 ;;
esac
case "$TEST_STATE" in
    disabled) echo "$diagnostic" ;;
    enabled)
        case "${0##*/}" in
            spctl) echo 'assessments enabled' ;;
            csrutil) echo 'System Integrity Protection status: enabled.' ;;
            fdesetup) echo 'FileVault is On.' ;;
        esac ;;
    empty) : ;;
    error) echo 'Permission denied' >&2 ;;
    mixed) echo "$diagnostic"; echo 'Unexpected error' >&2 ;;
    unexpected) echo 'Unrecognized status' ;;
esac
exit 1
STUB
chmod +x "$scratch/bin/stub"
for tool in uname sw_vers sysctl date df fdesetup csrutil spctl profiles route scutil ping ps; do
    ln -s stub "$scratch/bin/$tool"
done
for state in disabled enabled empty error mixed unexpected; do
    report=$(PATH="$scratch/bin:$PATH" TEST_STATE="$state" bash "$scratch/macos-vip-endpoint-triage.sh" --local)
    if [[ "$state" == disabled ]]; then
        expect 'Gatekeeper: Disabled (reported, exit 1)'
        expect 'SIP: Disabled (reported, exit 1)'
        expect 'FileVault: Disabled'
    else
        expect 'Gatekeeper: Unknown'
        expect 'SIP: Unknown'
        expect 'FileVault: Unknown'
    fi
done
for arg in --invalid ''; do
    code=0
    bash "$scratch/macos-vip-endpoint-triage.sh" "$arg" >/dev/null 2>&1 || code=$?
    [[ $code == 2 ]]
    checks=$((checks + 1))
done
code=0
bash "$scratch/macos-vip-endpoint-triage.sh" --fixture extra >/dev/null 2>&1 || code=$?
[[ $code == 2 ]]
checks=$((checks + 1))
printf 'Passed %s macOS fixture assertions.\n' "$checks"
