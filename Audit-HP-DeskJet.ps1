#Requires -Version 5.1
<#
.SYNOPSIS
  Read-only HP printer, installer and legacy uninstall audit for Windows 10/11.
.DESCRIPTION
  Investigates DeskJet 290/2900, ENVY 5460 and related HP packages, HP Easy Start,
  Easy Print, HP Smart and HP Scan. Looks for -2147467259 / 0x80004005.
  Does not repair, uninstall, execute cached installers, change policies,
  restart services, enable logs or submit print jobs. Creates a local report;
  Windows diagnostic tools may also write their normal diagnostic logs.
  Run in 64-bit Windows PowerShell as administrator, from the affected account.
.PARAMETER PrinterIP
  Optional printer IP address or hostname. Probes only specified/configured
  printer hosts (ICMP and TCP 80/443/631/9100/515), never the entire subnet.
.PARAMETER Days
  Event/log lookback, default 30 days.
.PARAMETER OutputDirectory
  Report location; defaults to Desktop (or TEMP if unavailable).
.PARAMETER ExtraLogDirectory
  Optional local directory containing extracted HP installer logs.
.EXAMPLE
  .\Audit-HP-DeskJet.ps1 -Days 45 -PrinterIP 192.168.1.50
.NOTES
  Report may contain user names, computer names, IPs, file paths and log details.
  Review before sharing. No upload is performed. No Win32_Product queries.
#>
[CmdletBinding()]
param(
    [string]$PrinterIP,
    [ValidateRange(1,180)][int]$Days = 30,
    [string]$OutputDirectory,
    [string]$ExtraLogDirectory
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'This audit requires Windows.' }
if (-not $OutputDirectory) {
    $OutputDirectory = [Environment]::GetFolderPath('Desktop')
    if (-not $OutputDirectory -or -not (Test-Path -LiteralPath $OutputDirectory)) { $OutputDirectory = $env:TEMP }
}
if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
    throw 'OutputDirectory must be an existing directory.'
}
$report = Join-Path $OutputDirectory ('Audit-HP-DeskJet-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.txt')
$since = (Get-Date).AddDays(-$Days)
$hp = '(?i)\bHP\b|Hewlett.?Packard|HPInc|HPPrint|HPSmart|HPScan|HPSetup|HPEasy|DeskJet|ENVY|Easy.?Start|Easy.?Print|VID_03F0'
$errPattern = '(?i)0x80004005|-2147467259|2147500037|no driver modules?|aucun module de pilote|return value 3|0x80070005|0x80070643|0x80070652|0x80070002|0x80070003|\b1603\b|\b1605\b|\b1612\b|\b1618\b|\b1625\b|\b1706\b|\b1722\b|\b1920\b|rollback|fatal error|access denied|failed|failure|erreur|echec|!!!'
$exactError = '(?i)0x80004005|-2147467259|2147500037|no driver modules?|aucun module de pilote'
$notes = New-Object 'System.Collections.Generic.List[string]'
$productCodes = New-Object 'System.Collections.Generic.List[string]'
function Note([string]$Message) {
    $notes.Add($Message)
    Write-Warning $Message
}
function Section([string]$Name,[scriptblock]$Action) {
    Write-Host ([Environment]::NewLine + '===== ' + $Name + ' =====') -ForegroundColor Cyan
    try { & $Action | Out-Host } catch { Note ('Section incomplete [' + $Name + ']: ' + $_.Exception.Message) }
}
function LocalPathState([string]$Path) {
    if (-not $Path) { return 'Not recorded' }
    $p = [Environment]::ExpandEnvironmentVariables($Path.Trim('"'))
    if ($p -notmatch '^[A-Za-z]:\\') { return 'Not checked (non-local or relative)' }
    try {
        $drive = New-Object System.IO.DriveInfo -ArgumentList $p.Substring(0,3)
        if ($drive.DriveType -ne [System.IO.DriveType]::Fixed) { return 'Not checked (not a fixed drive)' }
        if (Test-Path -LiteralPath $p -ErrorAction Stop) { return 'Present' }
        return 'Missing'
    } catch { return ('Unknown: ' + $_.Exception.Message) }
}
function CommandTarget([string]$Command) {
    if (-not $Command) { return '' }
    if ($Command -match '^\s*"([^"]+)"') { return $Matches[1] }
    if ($Command -match '^\s*(.+?\.(?:exe|msi|dll))(?=\s|$)') { return $Matches[1] }
    return ''
}
function ProductGuid([string]$Packed) {
    if ($Packed -notmatch '^[0-9a-fA-F]{32}$') { return '' }
    $a = $Packed.ToCharArray()
    [Array]::Reverse($a,0,8); [Array]::Reverse($a,8,4); [Array]::Reverse($a,12,4)
    for ($i=16; $i -lt 32; $i+=2) { $t=$a[$i]; $a[$i]=$a[$i+1]; $a[$i+1]=$t }
    return ([Guid]::ParseExact((-join $a),'N').ToString('B').ToUpperInvariant())
}
function ReadEvents([string]$Log,[string]$Provider,[string]$Match,[int]$Limit=150) {
    try {
        $meta = Get-WinEvent -ListLog $Log
        if (-not $meta.IsEnabled) { Write-Host "Disabled log: $Log"; return }
        $filter = @{LogName=$Log;StartTime=$since}
        if ($Provider) { $filter.ProviderName=$Provider }
        $events = @(Get-WinEvent -FilterHashtable $filter -MaxEvents 3000)
        if ($Match) { $events = @($events | Where-Object { $_.Message -match $Match }) }
        Write-Host "$Log : matching events (query capped at 3000, output capped at $Limit): $($events.Count)"
        $events | Select-Object -First $Limit TimeCreated,Id,LevelDisplayName,ProviderName,Message | Format-List
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { Write-Host "No events found: $Log / $Provider" }
        else { Write-Host "Log unavailable: $Log / $Provider : $($_.Exception.Message)" }
    }
}
function RecentLogFiles([string]$Root,[int]$Depth=2,[int]$MaxDirs=350) {
    if (-not $Root -or (LocalPathState $Root) -ne 'Present') { return }
    $pending = New-Object 'System.Collections.Generic.Queue[object]'
    $pending.Enqueue([pscustomobject]@{Path=$Root;Depth=0})
    $count=0
    while ($pending.Count -gt 0 -and $count -lt $MaxDirs) {
        $node=$pending.Dequeue(); $count++
        try { $items = @(Get-ChildItem -LiteralPath $node.Path -Force -ErrorAction Stop) }
        catch { Write-Host "Unable to enumerate $($node.Path): $($_.Exception.Message)"; continue }
        foreach ($item in $items) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($item.PSIsContainer) {
                if ($node.Depth -lt $Depth) { $pending.Enqueue([pscustomobject]@{Path=$item.FullName;Depth=($node.Depth+1)}) }
            } elseif ($item.Extension -match '^\.(log|txt|trace)$' -and $item.LastWriteTime -ge $since) {
                $item
            }
        }
    }
    if ($pending.Count -gt 0) { Write-Host "Directory search capped at $MaxDirs folders: $Root" }
}
function LogExcerpt([System.IO.FileInfo]$File,[switch]$SetupApi) {
    Write-Host "--- $($File.FullName) | $($File.LastWriteTime) | $($File.Length) bytes ---"
    try {
        if ($File.Length -gt 100MB) { Write-Host 'Skipped file over 100 MB'; return }
        $lines = @(Get-Content -LiteralPath $File.FullName -Tail 16000 -ErrorAction Stop)
        if ($SetupApi) {
            # Split SetupAPI tail into sections; retain the HP-related transactions
            # or transactions involving an INF already associated with HP.
            $blocks = ([string]::Join([Environment]::NewLine,$lines)) -split '(?m)(?=^>>>\s+\[)'
            $matching = @($blocks | Where-Object { $_ -match $hp -or $_ -match $exactError -or ($script:infPattern -and $_ -match $script:infPattern) })
            if (-not $matching.Count) { Write-Host 'No HP/known-INF/error sections found in last 16000 lines.' }
            foreach ($b in ($matching | Select-Object -Last 35)) {
                $bl = $b -split '\r?\n'
                if ($bl.Count -gt 250) { $bl | Select-Object -First 35; '[... truncated ...]'; $bl | Select-Object -Last 215 }
                else { $b }
            }
        } else {
            $matchesFound = @($lines | Select-String -Pattern $errPattern -Context 3,5 | Select-Object -Last 35)
            if (-not $matchesFound.Count) { Write-Host 'No known errors found in last 16000 lines.'; $lines | Select-Object -Last 15 }
            else { $matchesFound | ForEach-Object { $_.ToString() } }
        }
        if (($lines -join ' ') -match $exactError) { Note "Reported HP error signature found in: $($File.FullName) (context required)." }
    } catch { Note "Unable to read $($File.FullName): $($_.Exception.Message)" }
}

Start-Transcript -Path $report | Out-Null
try {
    Write-Host "HP printing and installer audit v2.0 | $(Get-Date -Format o) | lookback $Days days"
    Write-Host 'Read-only diagnostics. No installation, repair or removal is performed.'
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { Note 'Not elevated: MSI cache, driver store and event logs may be incomplete.' }
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { Note '32-bit shell on 64-bit Windows: run 64-bit Windows PowerShell for complete registry visibility.' }
    Section 'Windows, architecture, space, PowerShell' {
        Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture,LastBootUpTime | Format-List
        "Process architecture: $env:PROCESSOR_ARCHITECTURE; elevated: $isAdmin; PowerShell: $($PSVersionTable.PSVersion)"
        Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID,@{n='FreeGB';e={[math]::Round($_.FreeSpace/1GB,2)}} | Format-Table
    }
    Section 'Services: printing, discovery, MSI, device installs, update and Store' {
        $names = 'Spooler','PrintNotify','msiserver','RpcSs','DcomLaunch','PlugPlay','DeviceInstall','DsmSvc','fdPHost','FDResPub','SSDPSRV','upnphost','WlanSvc','BITS','wuauserv','AppXSvc','ClipSVC','InstallService'
        Get-CimInstance Win32_Service | Where-Object {$_.Name -in $names -or $_.Name -match $hp -or $_.DisplayName -match $hp} | Select-Object Name,DisplayName,State,StartMode,ExitCode | Format-Table -Wrap
        $sp = Get-Service Spooler
        if ($sp.Status -ne 'Running') { Note 'Print Spooler is not running.' }
        $msi = Get-CimInstance Win32_Service -Filter "Name='msiserver'"
        if ($msi.StartMode -eq 'Disabled') { Note 'Windows Installer service is disabled.' }
        Write-Host 'Stopped demand-start services are not necessarily abnormal.'
        Get-Process -Name msiexec,spoolsv,PrintIsolationHost,PrintFilterPipelineSvc -ErrorAction SilentlyContinue | Select-Object Name,Id,StartTime | Format-Table
        Get-Process | Where-Object {$_.ProcessName -match '^(HP|HPEasy|HPSetup)'} | Select-Object Name,Id | Format-Table
    }
    Section 'Pending restart and installer transaction indicators' {
        $paths = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\InProgress',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Installer\InProgress'
        )
        foreach ($p in $paths) {
            $present=Test-Path -LiteralPath $p
            "$p : $present"
            if ($present) { Note "Pending reboot or MSI transaction indicator: $p (verify; not proof of a stuck installer)." }
        }
        $sm=Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
        if ($sm.PendingFileRenameOperations) { Note 'Pending file rename operations exist.'; $sm.PendingFileRenameOperations }
    }
    Section 'HP Add/Remove Programs registrations (machine + affected user)' {
        $roots = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKCU:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
        )
        $entries = @(foreach ($root in $roots) {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            foreach ($k in (Get-ChildItem -LiteralPath $root -ErrorAction Continue)) {
                $v=Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction Continue
                if (-not $v -or (($v.DisplayName+' '+$v.Publisher+' '+$v.UninstallString) -notmatch $hp)) { continue }
                $code=''
                if ($k.PSChildName -match '^\{[a-fA-F0-9-]{36}\}$') { $code=$k.PSChildName.ToUpperInvariant() }
                elseif ($v.UninstallString -match '\{[a-fA-F0-9-]{36}\}') { $code=$Matches[0].ToUpperInvariant() }
                if ($code -and ($v.WindowsInstaller -eq 1 -or $v.UninstallString -match 'msiexec')) { $productCodes.Add($code) }
                $target = CommandTarget $v.UninstallString
                $state = LocalPathState $target
                if ($state -eq 'Missing') { Note "Uninstaller executable/package not found: $($v.DisplayName) | $target" }
                if (-not $v.UninstallString -and -not $v.QuietUninstallString) { Note "No uninstall command recorded: $($v.DisplayName) (may be intentional)." }
                [pscustomobject]@{
                    Name=$v.DisplayName; Version=$v.DisplayVersion; Publisher=$v.Publisher; InstallDate=$v.InstallDate
                    RegistryKey=$k.Name; ProductCode=$code; WindowsInstaller=$v.WindowsInstaller; SystemComponent=$v.SystemComponent
                    NoRemove=$v.NoRemove; UninstallString=$v.UninstallString; QuietUninstallString=$v.QuietUninstallString
                    UninstallTarget=$target; TargetState=$state; InstallLocation=$v.InstallLocation
                    InstallLocationState=(LocalPathState $v.InstallLocation); InstallSource=$v.InstallSource
                    InstallSourceState=(LocalPathState $v.InstallSource); ModifyPath=$v.ModifyPath
                }
            }
        })
        if (-not $entries.Count) { Write-Host 'No matching HP uninstall registrations visible.' }
        $entries | Format-List
    }
    Section 'Windows Installer product registrations and local MSI cache (all visible user SIDs)' {
        $root='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData'
        $found = New-Object 'System.Collections.Generic.List[string]'
        foreach ($sid in (Get-ChildItem -LiteralPath $root -ErrorAction Continue)) {
            $products=Join-Path $sid.PSPath 'Products'
            if (-not (Test-Path -LiteralPath $products)) { continue }
            foreach ($prod in (Get-ChildItem -LiteralPath $products -ErrorAction Continue)) {
                $ip=Join-Path $prod.PSPath 'InstallProperties'
                if (-not (Test-Path -LiteralPath $ip)) { continue }
                $v=Get-ItemProperty -LiteralPath $ip -ErrorAction Continue
                $guid=ProductGuid $prod.PSChildName
                if (-not $v -or ((($v.DisplayName+' '+$v.Publisher+' '+$v.InstallSource) -notmatch $hp) -and $guid -notin $productCodes)) { continue }
                if ($guid) { $found.Add($guid); $productCodes.Add($guid) }
                $state=LocalPathState $v.LocalPackage
                if ($state -eq 'Missing' -or $state -eq 'Not recorded') { Note "MSI cache missing or not recorded: $($v.DisplayName) | $guid | $($v.LocalPackage)" }
                [pscustomobject]@{
                    Name=$v.DisplayName; Version=$v.DisplayVersion; Publisher=$v.Publisher
                    ProductCode=$guid; PackedCode=$prod.PSChildName; SID=$sid.PSChildName
                    LocalPackage=$v.LocalPackage; CacheState=$state
                    InstallSource=$v.InstallSource; SourceState=(LocalPathState $v.InstallSource)
                    InstallLocation=$v.InstallLocation; UninstallString=$v.UninstallString
                } | Format-List
            }
        }
        foreach ($code in ($productCodes | Sort-Object -Unique)) {
            if ($code -notin $found) { Note "HP MSI product code has no visible matching UserData InstallProperties: $code (possible stale registration or inaccessible context)." }
        }
    }
    Section 'HP Store apps and provisioning' {
        Get-AppxPackage | Where-Object {$_.Name -match 'HP|Hewlett'} | Select-Object Name,Version,Architecture,Status,PackageFullName,InstallLocation | Format-List
        if ($isAdmin) {
            Get-AppxPackage -AllUsers | Where-Object {$_.Name -match 'HP|Hewlett'} | Select-Object Name,Version,Architecture,Status,PackageFullName,PackageUserInformation | Format-List
            Get-AppxProvisionedPackage -Online | Where-Object {$_.DisplayName -match 'HP|Hewlett'} | Select-Object DisplayName,Version,PackageName | Format-List
        }
    }
    Section 'Installer, driver and print policies (read only)' {
        foreach ($p in @(
            'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Installer',
            'HKCU:\SOFTWARE\Policies\Microsoft\Windows\Installer',
            'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceInstall\Restrictions',
            'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers',
            'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint',
            'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP',
            'HKLM:\SYSTEM\CurrentControlSet\Control\Print',
            'HKLM:\SYSTEM\CurrentControlSet\Control\Print\WPP',
            'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Printers'
        )) {
            Write-Host $p
            if (Test-Path -LiteralPath $p) {
                $v=Get-ItemProperty -LiteralPath $p
                $v | Select-Object * -ExcludeProperty PSPath,PSParentPath,PSChildName,PSDrive,PSProvider | Format-List
                if ($v.DisableMSI -eq 2) { Note 'DisableMSI=2 is configured.' }
                if ($null -ne $v.WindowsProtectedPrintGroupPolicyState) { Write-Host "WPP group policy state: $($v.WindowsProtectedPrintGroupPolicyState) (verify effective mode in Windows Settings)." }
                if ($v.WindowsProtectedPrintGroupPolicyState -eq 1 -or $v.WindowsProtectedPrintMode -eq 1 -or $v.WindowsProtectedPrintModeEnabled -eq 1) { Note 'Windows Protected Print Mode indicator enabled; verify effective mode in Windows Settings.' }
                if ($p -match 'Restrictions$') {
                    Get-ChildItem -LiteralPath $p -ErrorAction Continue | ForEach-Object {Get-ItemProperty -LiteralPath $_.PSPath} | Format-List
                }
            } else { 'Not configured / not present' }
        }
        Write-Host 'Policy registry is indicative only; effective settings may also depend on Windows edition, build, MDM or group policy.'
    }
    Section 'Print queues and driver/port mapping' {
        $q=@(Get-Printer)
        $d=@(Get-PrinterDriver)
        $p=@(Get-PrinterPort)
        $q | Format-Table Name,DriverName,PortName,PrinterStatus,Type -Wrap
        Get-CimInstance Win32_Printer | Select-Object Name,Default,WorkOffline,PrinterStatus,DetectedErrorState,ExtendedPrinterStatus | Format-List
        foreach ($item in $q) {
            if ($item.DriverName -notin $d.Name) { Note "Queue references a driver not returned by Get-PrinterDriver: $($item.Name) | $($item.DriverName)" }
            if ($item.PortName -notin $p.Name -and $item.Type -eq 'Local') { Note "Local queue references a port not returned by Get-PrinterPort: $($item.Name) | $($item.PortName)" }
            Write-Host "--- Jobs for $($item.Name) ---"
            try { Get-PrintJob -PrinterName $item.Name | Select-Object ID,JobStatus,SubmittedTime,Size | Format-Table } catch { Write-Host $_.Exception.Message }
        }
        foreach ($driver in ($d | Where-Object {$_.Name -match $hp -or $_.Manufacturer -match $hp})) {
            $usedBy=@($q | Where-Object {$_.DriverName -eq $driver.Name} | Select-Object -ExpandProperty Name)
            [pscustomobject]@{Driver=$driver.Name;Manufacturer=$driver.Manufacturer;InfPath=$driver.InfPath;Environment=$driver.PrinterEnvironment;Queues=($usedBy -join '; ')} | Format-List
            if ($usedBy.Count) { Write-Host 'Driver still has queue references; removal may be blocked until dependents are handled.' }
            foreach ($field in 'InfPath','DriverPath','ConfigFile','DataFile') {
                $path=$driver.$field
                $state=LocalPathState $path
                Write-Host "$field : $path ($state)"
                if ($state -eq 'Missing') { Note "HP driver file missing: $($driver.Name) | $field | $path" }
            }
        }
        $p | Select-Object Name,Description,PrinterHostAddress,PortNumber,Protocol,SNMPEnabled | Format-List
        $d | Select-Object Name,Manufacturer,MajorVersion,DriverVersion,PrinterEnvironment,InfPath,DriverPath,ConfigFile,DataFile | Format-List
    }
    Section 'Spool directory, print monitors and print processors' {
        $spool=Join-Path $env:SystemRoot 'System32\spool\PRINTERS'
        Get-ChildItem -LiteralPath $spool -Force | Select-Object Name,Length,LastWriteTime | Format-Table
        $printRoot='HKLM:\SYSTEM\CurrentControlSet\Control\Print'
        foreach ($k in (Get-ChildItem -LiteralPath (Join-Path $printRoot 'Monitors') -ErrorAction Continue)) {
            $v=Get-ItemProperty -LiteralPath $k.PSPath
            $path=$v.Driver
            if ($path -and $path -notmatch '[\\/]') { $path=Join-Path "$env:SystemRoot\System32" $path }
            [pscustomobject]@{Monitor=$k.PSChildName;Driver=$v.Driver;FileState=(LocalPathState $path)} | Format-List
        }
        foreach ($e in (Get-ChildItem -LiteralPath (Join-Path $printRoot 'Environments') -ErrorAction Continue)) {
            $pp=Join-Path $e.PSPath 'Print Processors'
            if (Test-Path -LiteralPath $pp) {
                Get-ChildItem -LiteralPath $pp | ForEach-Object {Get-ItemProperty -LiteralPath $_.PSPath} | Select-Object PSChildName,Driver | Format-Table
            }
        }
    }
    $script:infPattern=''
    Section 'PnP devices (including non-present legacy printers) and signed driver bindings' {
        $dev=@(Get-PnpDevice | Where-Object {$_.Class -in @('Printer','PrintQueue','Image','StillImage') -or $_.FriendlyName -match $hp -or $_.InstanceId -match '^USBPRINT|VID_03F0'})
        $dev | Select-Object Status,Class,FriendlyName,Present,Problem,InstanceId | Format-List
        Get-PnpDevice -PresentOnly | Where-Object {$_.Status -ne 'OK' -or $_.Class -eq 'USB'} | Select-Object Status,Class,FriendlyName,Problem,InstanceId | Format-Table -Wrap
        $signed=@(Get-CimInstance Win32_PnPSignedDriver | Where-Object {$_.DeviceClass -match 'PRINT|IMAGE' -or $_.DeviceName -match $hp -or $_.DriverProviderName -match $hp -or $_.DeviceID -match 'VID_03F0'})
        $signed | Select-Object DeviceName,DeviceID,DriverProviderName,DriverVersion,DriverDate,InfName,IsSigned | Format-List
        $infs=@($signed | Where-Object {$_.InfName -match '^oem\d+\.inf$'} | Select-Object -ExpandProperty InfName -Unique)
        if ($infs.Count) { $script:infPattern=($infs | ForEach-Object {[regex]::Escape($_)}) -join '|' }
    }
    Section 'Driver Store third-party packages' {
        # pnputil enumeration only; no /delete-driver or /add-driver.
        $out=& "$env:SystemRoot\System32\pnputil.exe" /enum-drivers 2>&1
        $exit=$LASTEXITCODE
        $out | Out-Host
        Write-Host "pnputil exit code: $exit"
        if ($exit -ne 0) { Note 'Driver Store enumeration failed.' }
        if ($isAdmin -and (Get-Command Get-WindowsDriver -ErrorAction SilentlyContinue)) {
            $packages=@(Get-WindowsDriver -Online | Where-Object {$_.ProviderName -match $hp -or $_.ClassName -match 'Print|Image'})
            $packages | Select-Object Driver,OriginalFileName,ProviderName,ClassName,Version,Date | Format-List
            $more=@($packages | Where-Object {$_.ProviderName -match $hp -and $_.Driver -match '^oem\d+\.inf$'} | Select-Object -ExpandProperty Driver -Unique)
            if ($more.Count) {
                $patterns=@($script:infPattern) + @($more | ForEach-Object {[regex]::Escape($_)})
                $script:infPattern=($patterns | Where-Object {$_}) -join '|'
            }
        }
    }
    Section 'Network and firewall profile (no changes)' {
        Get-NetIPConfiguration | Format-List InterfaceAlias,IPv4Address,IPv4DefaultGateway
        Get-NetConnectionProfile | Format-Table Name,InterfaceAlias,NetworkCategory
        & netsh.exe wlan show interfaces
        Get-NetNeighbor -AddressFamily IPv4 | Format-Table IPAddress,LinkLayerAddress,State
        Get-NetFirewallProfile | Format-Table Name,Enabled,DefaultInboundAction,DefaultOutboundAction
    }
    Section 'Printer-specific network probes' {
        $targets=@($PrinterIP)
        try { $targets+=@(Get-PrinterPort | Where-Object {$_.PrinterHostAddress} | Select-Object -ExpandProperty PrinterHostAddress) } catch { Write-Host $_.Exception.Message }
        $targets=@($targets | Where-Object {$_} | Sort-Object -Unique)
        if (-not $targets.Count) { Write-Host 'No printer host found; rerun with -PrinterIP if known.' }
        foreach ($target in $targets) {
            Write-Host "--- $target ---"
            try { Test-Connection -ComputerName $target -Count 1 -ErrorAction Stop | Format-Table Address,ResponseTime } catch { Write-Host "ICMP no reply: $($_.Exception.Message)" }
            foreach ($port in 80,443,631,9100,515) {
                $client=New-Object Net.Sockets.TcpClient
                try {
                    $ar=$client.BeginConnect($target,$port,$null,$null)
                    if ($ar.AsyncWaitHandle.WaitOne(1500)) { $client.EndConnect($ar); "TCP $port : open" }
                    else { "TCP $port : timed out" }
                } catch { "TCP $port : $($_.Exception.Message)" } finally { $client.Close() }
            }
        }
        Write-Host 'A closed port does not prove a fault; supported protocols vary by model.'
    }
    Section 'Windows events: MSI, application crashes, deployment and print' {
        $eventMatch=$hp+'|'+$exactError
        $codes=@($productCodes | Sort-Object -Unique | ForEach-Object {[regex]::Escape($_)})
        if ($codes.Count) { $eventMatch+='|'+($codes -join '|') }
        # Include all MSI events in lookback: generic installer failures can omit HP.
        ReadEvents 'Application' 'MsiInstaller' '' 200
        foreach ($provider in 'Application Error','Windows Error Reporting','Application Hang') {
            ReadEvents 'Application' $provider ($eventMatch+'|msiexec|spoolsv|PrintIsolationHost') 80
        }
        ReadEvents 'Microsoft-Windows-PrintService/Admin' '' '' 100
        ReadEvents 'Microsoft-Windows-PrintService/Operational' '' '' 100
        ReadEvents 'Microsoft-Windows-DeviceSetupManager/Admin' '' '' 80
        ReadEvents 'Microsoft-Windows-Kernel-PnP/Configuration' '' ($eventMatch+'|USBPRINT|oem\d+\.inf') 80
        ReadEvents 'Microsoft-Windows-AppXDeploymentServer/Operational' '' $eventMatch 80
        ReadEvents 'Microsoft-Windows-CodeIntegrity/Operational' '' ($eventMatch+'|print|spool|msiexec') 80
        ReadEvents 'Microsoft-Windows-AppLocker/EXE and DLL' '' ($eventMatch+'|msiexec|print') 50
        ReadEvents 'Microsoft-Windows-AppLocker/MSI and Script' '' ($eventMatch+'|msiexec') 50
        ReadEvents 'System' 'Service Control Manager' ($eventMatch+'|spool|spouleur|Windows Installer|msiserver') 100
    }
    Section 'SetupAPI device and application installation log excerpts' {
        foreach ($name in 'setupapi.dev.log','setupapi.app.log','setupapi.dev.log.old','setupapi.app.log.old') {
            $file=Join-Path "$env:SystemRoot\INF" $name
            if (Test-Path -LiteralPath $file -PathType Leaf) { LogExcerpt (Get-Item -LiteralPath $file) -SetupApi }
            else { "Not found: $file" }
        }
    }
    Section 'HP installer and MSI logs (bounded local search)' {
        $roots=@(
            $env:TEMP, "$env:SystemRoot\Temp",
            "$env:ProgramData\HP", "$env:ProgramData\Hewlett-Packard",
            "$env:LOCALAPPDATA\HP", "$env:LOCALAPPDATA\Hewlett-Packard",
            "$env:APPDATA\HP", "$env:APPDATA\Hewlett-Packard",
            "$env:SystemDrive\SWSetup", "$env:SystemDrive\HP"
        )
        if ($ExtraLogDirectory) { $roots+=$ExtraLogDirectory }
        $logs=@(foreach ($root in ($roots | Where-Object {$_} | Sort-Object -Unique)) {
            Write-Host "Search: $root"
            RecentLogFiles $root 4 | Where-Object {
                $_.FullName -match $hp -or $_.Name -match '(?i)^msi.*\.log$|setup|install|uninstall|driver|hpx' -or ($ExtraLogDirectory -and $_.FullName.StartsWith($ExtraLogDirectory,[StringComparison]::OrdinalIgnoreCase))
            }
        })
        $logs=@($logs | Sort-Object FullName -Unique | Sort-Object LastWriteTime -Descending)
        Write-Host "Candidate text logs: $($logs.Count); inspecting latest 45."
        foreach ($file in ($logs | Select-Object -First 45)) { LogExcerpt $file }
        if (-not $logs.Count) { Write-Host 'No candidate files found. Installer logging may not have been enabled or files may have been removed.' }
    }
    Section 'Summary: observations, not confirmed root causes' {
        if ($notes.Count) { $notes | Sort-Object -Unique | ForEach-Object {"- $_"} }
        else { 'No automatic warning raised. Review events, queue dependencies and log excerpts.' }
        '0x80004005 is generic E_FAIL; HP message and transaction context identify the actual failing operation.'
        'Do not delete MSI cache, OEM INF, registry entries or unrelated HP laptop software blindly.'
        'If a transaction is not captured, reproduce the failing HP install/uninstall manually if safe, record the time and rerun this audit immediately.'
        'Optional physical check: make a standalone photocopy on the new printer, then test USB and Wi-Fi independently.'
    }
} finally {
    Stop-Transcript | Out-Null
    Write-Host "Audit report: $report" -ForegroundColor Green
    Write-Host 'Review locally for sensitive details before sharing.'
}
