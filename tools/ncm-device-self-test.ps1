param(
    [string]$Serial = "",
    [string]$AdbPath = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe",
    [string]$PhoneIp = "192.168.42.129",
    [string]$ComputerIp = "192.168.42.2",
    [string]$DeviceMac = "02:42:AC:11:00:02",
    [string]$HostMac = "02:42:AC:11:00:03"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
$repoRoot = Split-Path -Parent $PSScriptRoot
$runtimeSource = Join-Path $repoRoot "UI\assets\ncm\ncm_runtime.sh"
$runtimePath = "/data/adb/usb_sub/ncm/ncm_runtime.sh"
$managerConfig = "/data/adb/usb_sub/manager_config.json"
$backupConfig = "/data/adb/usb_sub/ncm/self-test-config.backup"
$testConfig = "/data/adb/usb_sub/ncm/self-test-config.json"
$resultPath = "/data/adb/usb_sub/ncm/self-test.json"
$startedAt = (Get-Date).ToString("o")
$stages = [ordered]@{}
$testFailure = $null
$originalConfigExists = $false

if (-not (Test-Path -LiteralPath $AdbPath)) { throw "adb_not_found: $AdbPath" }
if (-not (Test-Path -LiteralPath $runtimeSource)) { throw "runtime_script_not_found: $runtimeSource" }

function Invoke-Adb {
    param([string[]]$Arguments)
    $output = & $AdbPath -s $Serial @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "adb_failed: $($output -join [Environment]::NewLine)" }
    return ($output -join "`n")
}

function Invoke-RootScript {
    param([string]$Script)
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script))
    return Invoke-Adb -Arguments @("shell", "su", "-c", "echo $encoded | base64 -d | sh")
}

function Invoke-CoreRequest {
    param([string]$Request)
    $script = @"
response_file=/data/adb/usb_sub/ncm/.self-test-response.`$
rm -f "`$response_file"
printf '%s\n' '$Request' | toybox nc -q 30 -w 10 -U /data/adb/usb_sub/usb.sock > "`$response_file" &
client_pid=`$!
attempt=0
while [ "`$attempt" -lt 400 ]; do
  [ -s "`$response_file" ] && break
  kill -0 "`$client_pid" 2>/dev/null || break
  sleep 0.05
  attempt=`$((attempt + 1))
done
kill "`$client_pid" 2>/dev/null || true
wait "`$client_pid" 2>/dev/null || true
head -n 1 "`$response_file" 2>/dev/null || true
rm -f "`$response_file"
"@
    return (Invoke-RootScript -Script $script).Trim()
}

function Assert-OkResponse {
    param([string]$Response, [string]$Stage)
    if ($Response -ne "OK" -and -not $Response.StartsWith("OK ")) { throw "$Stage`: $Response" }
}

if ([string]::IsNullOrWhiteSpace($Serial)) {
    $wireless = @(
        (& $AdbPath devices 2>&1) | Where-Object { $_ -match '^(.+\._adb-tls-connect\._tcp)\s+device$' } |
            ForEach-Object { $Matches[1] }
    )
    if ($wireless.Count -ne 1) { throw "wireless_device_count_invalid: expected=1 actual=$($wireless.Count)" }
    $Serial = $wireless[0]
}

try {
    $model = (Invoke-Adb -Arguments @("shell", "getprop", "ro.product.model")).Trim()
    if ((Invoke-RootScript -Script "id") -notmatch 'uid=0') { throw "root_unavailable" }
    $stages.preflight = [ordered]@{ status = "passed"; serial = $Serial; model = $model }

    Invoke-Adb -Arguments @("push", $runtimeSource, "/data/local/tmp/hyperusb-ncm-runtime.sh") | Out-Null
    Invoke-RootScript -Script "mkdir -p /data/adb/usb_sub/ncm; chmod 700 /data/adb/usb_sub/ncm; cp /data/local/tmp/hyperusb-ncm-runtime.sh $runtimePath; chown 0:0 $runtimePath; chmod 700 $runtimePath" | Out-Null
    $stages.runtime_deploy = [ordered]@{ status = "passed" }

    $originalConfigExists = (Invoke-RootScript -Script "if [ -f $managerConfig ]; then cp $managerConfig $backupConfig; echo yes; else echo no; fi").Trim() -eq "yes"
    $testConfigObject = [ordered]@{
        device = [ordered]@{ manufacturer = "HyperUSB"; product = "HyperUSB NCM Self Test"; serialNumber = "HYPERUSB-NCM-SELFTEST" }
        ncm = [ordered]@{ enabled = $true; deviceMac = $DeviceMac; hostMac = $HostMac }
    }
    $testJson = $testConfigObject | ConvertTo-Json -Compress -Depth 6
    $testJsonBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($testJson))
    Invoke-RootScript -Script "echo $testJsonBase64 | base64 -d > $testConfig; chmod 600 $testConfig" | Out-Null

    $applyResponse = Invoke-CoreRequest -Request "SET $testConfig"
    Assert-OkResponse -Response $applyResponse -Stage "core_apply"
    $stages.core_apply = [ordered]@{ status = "passed"; response = $applyResponse }

    $networkResponse = Invoke-CoreRequest -Request "NET_STATUS"
    Assert-OkResponse -Response $networkResponse -Stage "interface_discovery"
    $network = $networkResponse.Substring(3) | ConvertFrom-Json
    if (-not $network.enabled -or [string]::IsNullOrWhiteSpace($network.ifname)) { throw "interface_discovery: no active interface" }
    $ifname = [string]$network.ifname
    $stages.interface_discovery = [ordered]@{ status = "passed"; ifname = $ifname }

    Start-Sleep -Milliseconds 1200
    Invoke-RootScript -Script "$runtimePath start --ifname '$ifname' --phone-ip '$PhoneIp' --computer-ip '$ComputerIp' --host-mac '$HostMac' --dhcp true --mode direct --tunnel ''" | Out-Null

    $verifyScript = @"
set -e
ip -o -4 addr show dev '$ifname' | grep -q ' $PhoneIp/24 '
pid=`$(cat /data/adb/usb_sub/ncm/dnsmasq.pid)
kill -0 "`$pid"
iptables -C FORWARD -j HYPERUSB_NCM_FORWARD
iptables -t nat -C POSTROUTING -j HYPERUSB_NCM_POSTROUTING
[ "`$(sysctl -n net.ipv4.ip_forward)" = 1 ]
egress=`$(sed -n 's/^egress=//p' /data/adb/usb_sub/ncm/state)
[ -n "`$egress" ]
printf 'egress=%s\ndnsmasq_pid=%s\n' "`$egress" "`$pid"
"@
    $verified = Invoke-RootScript -Script $verifyScript
    $details = [ordered]@{}
    foreach ($line in $verified -split "`n") {
        $parts = $line -split '=', 2
        if ($parts.Count -eq 2) { $details[$parts[0]] = $parts[1] }
    }
    $stages.ip_configuration = [ordered]@{ status = "passed"; phoneIp = $PhoneIp }
    $stages.dhcp_start = [ordered]@{ status = "passed"; pid = $details.dnsmasq_pid; targetIp = $ComputerIp }
    $stages.firewall_filter = [ordered]@{ status = "passed" }
    $stages.nat_masquerade = [ordered]@{ status = "passed" }
    $stages.direct_egress = [ordered]@{ status = "passed"; interface = $details.egress }
    $stages.clash_egress = [ordered]@{ status = "skipped"; reason = "direct_mode_test" }
} catch {
    $testFailure = $_.Exception.Message
} finally {
    try { Invoke-RootScript -Script "if [ -x $runtimePath ]; then $runtimePath stop; fi" | Out-Null } catch {}
    try {
        if ($originalConfigExists) {
            $restoreResponse = Invoke-CoreRequest -Request "SET $backupConfig"
            Assert-OkResponse -Response $restoreResponse -Stage "restore_config"
            Invoke-RootScript -Script "cp $backupConfig $managerConfig; chmod 600 $managerConfig" | Out-Null
        } else {
            $emptyBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("{}"))
            Invoke-RootScript -Script "echo $emptyBase64 | base64 -d > $testConfig" | Out-Null
            Assert-OkResponse -Response (Invoke-CoreRequest -Request "SET $testConfig") -Stage "restore_config"
        }
        $stages.cleanup_restore = [ordered]@{ status = "passed" }
    } catch {
        $stages.cleanup_restore = [ordered]@{ status = "failed"; error = $_.Exception.Message }
        if ($null -eq $testFailure) { $testFailure = $_.Exception.Message }
    }
    try { Invoke-RootScript -Script "rm -f $backupConfig $testConfig /data/local/tmp/hyperusb-ncm-runtime.sh" | Out-Null } catch {}
}

$result = [ordered]@{
    passed = ($null -eq $testFailure)
    startedAt = $startedAt
    finishedAt = (Get-Date).ToString("o")
    stages = $stages
    error = $testFailure
}
$resultJson = $result | ConvertTo-Json -Depth 8
$resultCompact = $result | ConvertTo-Json -Compress -Depth 8
$resultBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($resultCompact))
try { Invoke-RootScript -Script "echo $resultBase64 | base64 -d > $resultPath; chmod 600 $resultPath" | Out-Null } catch {}
$resultJson
if ($null -ne $testFailure) { exit 1 }
