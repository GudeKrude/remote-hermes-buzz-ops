[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9a-fA-F]{64}$')]
    [string]$AgentPubkey,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$AgentName,

    [string]$StorePath = (Join-Path $env:APPDATA 'xyz.block.buzz.app\agents\managed-agents.json'),
    [string]$BuzzExe = (Join-Path $env:LOCALAPPDATA 'Buzz\buzz-desktop.exe'),
    [string]$TemplateSlug,
    [string]$ExpectedBuzzVersion = '0.5.5',
    [switch]$AllowUntestedBuzzVersion,
    [switch]$OfflineStore,
    [switch]$Apply,
    [switch]$RestartBuzz,
    [ValidateRange(1, 300)]
    [int]$LockTimeoutSeconds = 30
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$ordinal = [System.StringComparison]::Ordinal
$ordinalIgnoreCase = [System.StringComparison]::OrdinalIgnoreCase

if (-not ('RemoteHermesBuzzOps.NativeMethods' -as [type])) {
    Add-Type -Namespace RemoteHermesBuzzOps -Name NativeMethods -MemberDefinition @'
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
private struct SecurityAttributes
{
    public int Length;
    public System.IntPtr SecurityDescriptor;
    [System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
    public bool InheritHandle;
}

[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true, EntryPoint = "CreateFileW")]
private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(
    string fileName,
    uint desiredAccess,
    uint shareMode,
    ref SecurityAttributes securityAttributes,
    uint creationDisposition,
    uint flagsAndAttributes,
    System.IntPtr templateFile);

[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true, EntryPoint = "CreateDirectoryW")]
[return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
private static extern bool CreateDirectory(string path, ref SecurityAttributes securityAttributes);

private static SecurityAttributes BuildSecurityAttributes(byte[] securityDescriptor, out System.IntPtr descriptorPointer)
{
    descriptorPointer = System.Runtime.InteropServices.Marshal.AllocHGlobal(securityDescriptor.Length);
    System.Runtime.InteropServices.Marshal.Copy(securityDescriptor, 0, descriptorPointer, securityDescriptor.Length);
    SecurityAttributes attributes = new SecurityAttributes();
    attributes.Length = System.Runtime.InteropServices.Marshal.SizeOf(typeof(SecurityAttributes));
    attributes.SecurityDescriptor = descriptorPointer;
    attributes.InheritHandle = false;
    return attributes;
}

public static void CreatePrivateDirectory(string path, byte[] securityDescriptor)
{
    System.IntPtr descriptorPointer;
    SecurityAttributes attributes = BuildSecurityAttributes(securityDescriptor, out descriptorPointer);
    try
    {
        if (!CreateDirectory(path, ref attributes))
        {
            throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error(), "Owner-only backup directory creation failed");
        }
    }
    finally
    {
        System.Runtime.InteropServices.Marshal.FreeHGlobal(descriptorPointer);
    }
}

public static void WritePrivateFile(string path, byte[] content, byte[] securityDescriptor)
{
    System.IntPtr descriptorPointer;
    SecurityAttributes attributes = BuildSecurityAttributes(securityDescriptor, out descriptorPointer);
    try
    {
        Microsoft.Win32.SafeHandles.SafeFileHandle handle = CreateFile(path, 0x40000000, 0, ref attributes, 1, 0x80000080, System.IntPtr.Zero);
        if (handle.IsInvalid)
        {
            int errorCode = System.Runtime.InteropServices.Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new System.ComponentModel.Win32Exception(errorCode, "Owner-only backup file creation failed");
        }
        using (handle)
        using (System.IO.FileStream stream = new System.IO.FileStream(handle, System.IO.FileAccess.Write))
        {
            stream.Write(content, 0, content.Length);
            stream.Flush(true);
        }
    }
    finally
    {
        System.Runtime.InteropServices.Marshal.FreeHGlobal(descriptorPointer);
    }
}
'@
}

function Test-StringEqual {
    param([AllowNull()][string]$Left, [AllowNull()][string]$Right, [switch]$IgnoreCase)
    $comparison = if ($IgnoreCase) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    return [string]::Equals($Left, $Right, $comparison)
}

function Get-ThreePartVersion {
    param([AllowNull()][string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $match = [regex]::Match($Value, '\d+\.\d+\.\d+')
    if (-not $match.Success) { return $null }
    return ([version]$match.Value).ToString(3)
}

function Split-TopLevelJsonArray {
    param([Parameter(Mandatory = $true)][string]$Json)

    $trimmed = $Json.Trim()
    if ($trimmed.Length -lt 2 -or $trimmed[0] -ne '[' -or $trimmed[$trimmed.Length - 1] -ne ']') {
        throw 'Buzz agent store must be a top-level JSON array'
    }

    $items = New-Object 'System.Collections.Generic.List[string]'
    $start = -1
    $depth = 0
    $inString = $false
    $escaped = $false

    for ($index = 1; $index -lt ($trimmed.Length - 1); $index++) {
        $character = $trimmed[$index]

        if ($inString) {
            if ($escaped) { $escaped = $false; continue }
            if ($character -eq '\') { $escaped = $true; continue }
            if ($character -eq '"') { $inString = $false }
            continue
        }

        if ($start -lt 0) {
            if ([char]::IsWhiteSpace($character) -or $character -eq ',') { continue }
            if ($character -ne '{') { throw "Expected a JSON object at array offset $index" }
            $start = $index
        }

        if ($character -eq '"') { $inString = $true; continue }
        if ($character -eq '{' -or $character -eq '[') { $depth++ }
        if ($character -eq '}' -or $character -eq ']') {
            $depth--
            if ($depth -lt 0) { throw 'Malformed JSON nesting in Buzz agent store' }
            if ($depth -eq 0) {
                $items.Add($trimmed.Substring($start, $index - $start + 1))
                $start = -1
            }
        }
    }

    if ($inString -or $depth -ne 0 -or $start -ge 0) { throw 'Incomplete JSON object in Buzz agent store' }
    return $items.ToArray()
}

function Get-JsonStringEnd {
    param([Parameter(Mandatory = $true)][string]$Json, [Parameter(Mandatory = $true)][int]$Start)
    if ($Json[$Start] -ne '"') { throw 'JSON string does not start with a quote' }
    $escaped = $false
    for ($index = $Start + 1; $index -lt $Json.Length; $index++) {
        $character = $Json[$index]
        if ($escaped) { $escaped = $false; continue }
        if ($character -eq '\') { $escaped = $true; continue }
        if ($character -eq '"') { return $index }
    }
    throw 'Unterminated JSON string'
}

function Get-TopLevelJsonPropertySpan {
    param([Parameter(Mandatory = $true)][string]$JsonObject, [Parameter(Mandatory = $true)][string]$Name)

    $text = $JsonObject
    if ($text.Length -lt 2 -or $text[0] -ne '{' -or $text[$text.Length - 1] -ne '}') { throw 'Expected a JSON object without surrounding whitespace' }
    $index = 1

    while ($index -lt ($text.Length - 1)) {
        while ($index -lt ($text.Length - 1) -and ([char]::IsWhiteSpace($text[$index]) -or $text[$index] -eq ',')) { $index++ }
        if ($index -ge ($text.Length - 1)) { break }
        if ($text[$index] -ne '"') { throw "Malformed property name at object offset $index" }

        $nameEnd = Get-JsonStringEnd -Json $text -Start $index
        $nameToken = $text.Substring($index, $nameEnd - $index + 1)
        $propertyName = ConvertFrom-Json -InputObject $nameToken
        $index = $nameEnd + 1
        while ($index -lt $text.Length -and [char]::IsWhiteSpace($text[$index])) { $index++ }
        if ($index -ge $text.Length -or $text[$index] -ne ':') { throw "Missing colon after property '$propertyName'" }
        $index++
        while ($index -lt $text.Length -and [char]::IsWhiteSpace($text[$index])) { $index++ }
        $valueStart = $index
        if ($valueStart -ge $text.Length) { throw "Missing value for property '$propertyName'" }

        if ($text[$valueStart] -eq '"') {
            $valueEnd = (Get-JsonStringEnd -Json $text -Start $valueStart) + 1
        } elseif ($text[$valueStart] -eq '{' -or $text[$valueStart] -eq '[') {
            $open = $text[$valueStart]
            $close = if ($open -eq '{') { '}' } else { ']' }
            $nestedDepth = 0
            $nestedString = $false
            $nestedEscaped = $false
            $valueEnd = -1
            for ($cursor = $valueStart; $cursor -lt $text.Length; $cursor++) {
                $character = $text[$cursor]
                if ($nestedString) {
                    if ($nestedEscaped) { $nestedEscaped = $false; continue }
                    if ($character -eq '\') { $nestedEscaped = $true; continue }
                    if ($character -eq '"') { $nestedString = $false }
                    continue
                }
                if ($character -eq '"') { $nestedString = $true; continue }
                if ($character -eq $open) { $nestedDepth++ }
                if ($character -eq $close) {
                    $nestedDepth--
                    if ($nestedDepth -eq 0) { $valueEnd = $cursor + 1; break }
                }
            }
            if ($valueEnd -lt 0) { throw "Unterminated nested value for property '$propertyName'" }
        } else {
            $valueEnd = $valueStart
            while ($valueEnd -lt $text.Length -and $text[$valueEnd] -ne ',' -and $text[$valueEnd] -ne '}') { $valueEnd++ }
            while ($valueEnd -gt $valueStart -and [char]::IsWhiteSpace($text[$valueEnd - 1])) { $valueEnd-- }
        }

        if ([string]::Equals([string]$propertyName, $Name, [System.StringComparison]::Ordinal)) {
            return [pscustomobject]@{ Start = $valueStart; End = $valueEnd }
        }
        $index = $valueEnd
    }
    return $null
}

function Set-TopLevelJsonProperty {
    param(
        [Parameter(Mandatory = $true)][string]$JsonObject,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$ValueJson,
        [switch]$AllowNew
    )

    $span = Get-TopLevelJsonPropertySpan -JsonObject $JsonObject -Name $Name
    if ($null -ne $span) {
        return $JsonObject.Substring(0, $span.Start) + $ValueJson + $JsonObject.Substring($span.End)
    }
    if (-not $AllowNew) { throw "Required template property '$Name' is missing" }

    $insertAt = $JsonObject.LastIndexOf('}')
    if ($insertAt -lt 0) { throw 'Expected a JSON object while adding a property' }
    $body = $JsonObject.Substring(1, $insertAt - 1).Trim()
    $separator = if ($body.Length -gt 0) { ',' } else { '' }
    $encodedName = ConvertTo-Json -InputObject $Name -Compress
    return $JsonObject.Substring(0, $insertAt) + $separator + $encodedName + ':' + $ValueJson + $JsonObject.Substring($insertAt)
}

function Read-BuzzStore {
    param([Parameter(Mandatory = $true)][string]$Path)
    $raw = [System.IO.File]::ReadAllText($Path, $utf8NoBom)
    if ([string]::IsNullOrWhiteSpace($raw)) { throw 'Buzz agent store is empty' }
    $rawRecords = @(Split-TopLevelJsonArray -Json $raw)
    if ($rawRecords.Count -eq 0) { throw 'Buzz agent store contains no agent records' }
    $records = @()
    for ($index = 0; $index -lt $rawRecords.Count; $index++) {
        try { $object = ConvertFrom-Json -InputObject $rawRecords[$index] } catch { throw "Buzz agent record $index is invalid JSON: $($_.Exception.Message)" }
        $records += [pscustomobject]@{ Index = $index; Raw = $rawRecords[$index]; Object = $object }
    }
    return [pscustomobject]@{ Raw = $raw; Records = $records }
}

function Get-RepairPlan {
    param([Parameter(Mandatory = $true)]$Store)

    $instances = @($Store.Records | Where-Object {
        -not [string]::IsNullOrWhiteSpace([string]$_.Object.pubkey) -and
        (Test-StringEqual ([string]$_.Object.pubkey) $AgentPubkey -IgnoreCase)
    })
    if ($instances.Count -ne 1) { throw "Expected one instance for $AgentPubkey; found $($instances.Count)" }
    $instance = $instances[0]
    if (-not (Test-StringEqual ([string]$instance.Object.runtime) 'hermes') -or -not (Test-StringEqual ([string]$instance.Object.backend.type) 'provider')) {
        throw 'Target is not an externally managed Hermes provider instance'
    }
    if ($instance.Object.PSObject.Properties.Name -contains 'private_key_nsec') { throw 'Target instance contains private_key_nsec; refusing to copy or rewrite it' }

    $canonicalPubkey = [string]$instance.Object.pubkey
    if ($canonicalPubkey -notmatch '^[0-9a-fA-F]{64}$') { throw 'Stored instance pubkey is not 64 hexadecimal characters' }

    $existingDefinitions = @($Store.Records | Where-Object {
        [string]::IsNullOrWhiteSpace([string]$_.Object.pubkey) -and
        (Test-StringEqual ([string]$_.Object.runtime) 'hermes') -and
        (Test-StringEqual ([string]$_.Object.slug) $canonicalPubkey -IgnoreCase)
    })
    if ($existingDefinitions.Count -gt 1) { throw "Multiple definitions already use $canonicalPubkey" }

    $updatedRaw = @($Store.Records | ForEach-Object { $_.Raw })
    $definitionWasCreated = $false
    if ($existingDefinitions.Count -eq 1) {
        $definition = $existingDefinitions[0]
        if ($definition.Object.PSObject.Properties.Name -contains 'private_key_nsec') { throw 'Target definition contains private_key_nsec; refusing to rewrite it' }
        $definitionRaw = Set-TopLevelJsonProperty -JsonObject $definition.Raw -Name 'slug' -ValueJson (ConvertTo-Json -InputObject $canonicalPubkey -Compress)
        $updatedRaw[$definition.Index] = $definitionRaw
    } else {
        $templates = @($Store.Records | Where-Object {
            $isKeylessHermes = [string]::IsNullOrWhiteSpace([string]$_.Object.pubkey) -and (Test-StringEqual ([string]$_.Object.runtime) 'hermes')
            $isLocal = Test-StringEqual ([string]$_.Object.backend.type) 'local'
            $isRequested = [string]::IsNullOrWhiteSpace($TemplateSlug) -or (Test-StringEqual ([string]$_.Object.slug) $TemplateSlug)
            $isDifferent = -not (Test-StringEqual ([string]$_.Object.slug) $canonicalPubkey -IgnoreCase)
            $isKeylessHermes -and $isLocal -and $isRequested -and $isDifferent
        })
        if ($templates.Count -ne 1) {
            throw "Expected one compatible keyless local Hermes definition template; found $($templates.Count). Supply -TemplateSlug or create a definition through Buzz first."
        }
        $template = $templates[0]
        if ($template.Object.PSObject.Properties.Name -contains 'private_key_nsec') { throw 'Selected definition template contains private_key_nsec; refusing to clone it' }
        $definitionRaw = Set-TopLevelJsonProperty -JsonObject $template.Raw -Name 'slug' -ValueJson (ConvertTo-Json -InputObject $canonicalPubkey -Compress)
        $definitionRaw = Set-TopLevelJsonProperty -JsonObject $definitionRaw -Name 'name' -ValueJson (ConvertTo-Json -InputObject $AgentName -Compress)
        if ($template.Object.PSObject.Properties.Name -contains 'display_name') {
            $definitionRaw = Set-TopLevelJsonProperty -JsonObject $definitionRaw -Name 'display_name' -ValueJson (ConvertTo-Json -InputObject $AgentName -Compress)
        }
        $definitionWasCreated = $true
    }

    $instanceRaw = Set-TopLevelJsonProperty -JsonObject $instance.Raw -Name 'persona_id' -ValueJson (ConvertTo-Json -InputObject $canonicalPubkey -Compress) -AllowNew
    if ($definitionWasCreated) {
        $newRecords = @()
        for ($index = 0; $index -lt $updatedRaw.Count; $index++) {
            if ($index -eq $instance.Index) { $newRecords += $definitionRaw }
            if ($index -eq $instance.Index) { $newRecords += $instanceRaw } else { $newRecords += $updatedRaw[$index] }
        }
        $updatedRaw = $newRecords
    } else {
        $updatedRaw[$instance.Index] = $instanceRaw
    }

    $json = "[`r`n" + ($updatedRaw -join ",`r`n") + "`r`n]`r`n"
    $checkRecords = @(Split-TopLevelJsonArray -Json $json | ForEach-Object { ConvertFrom-Json -InputObject $_ })
    $checkDefinitions = @($checkRecords | Where-Object {
        [string]::IsNullOrWhiteSpace([string]$_.pubkey) -and
        (Test-StringEqual ([string]$_.runtime) 'hermes') -and
        (Test-StringEqual ([string]$_.slug) $canonicalPubkey)
    })
    $checkInstances = @($checkRecords | Where-Object { Test-StringEqual ([string]$_.pubkey) $canonicalPubkey })
    $expectedCount = $Store.Records.Count + $(if ($definitionWasCreated) { 1 } else { 0 })
    if ($checkRecords.Count -ne $expectedCount) { throw "Record conservation failed: expected $expectedCount, found $($checkRecords.Count)" }
    if ($checkDefinitions.Count -ne 1) { throw 'Definition validation failed' }
    if ($checkInstances.Count -ne 1 -or -not (Test-StringEqual ([string]$checkInstances[0].persona_id) $canonicalPubkey)) { throw 'Instance validation failed' }
    if (($checkDefinitions[0].PSObject.Properties.Name -contains 'private_key_nsec') -or ($checkInstances[0].PSObject.Properties.Name -contains 'private_key_nsec')) {
        throw 'Unexpected private-key field found; refusing to install'
    }

    $unchanged = (-not $definitionWasCreated) -and (Test-StringEqual ([string]$instance.Object.persona_id) $canonicalPubkey)
    if ($existingDefinitions.Count -eq 1) { $unchanged = $unchanged -and (Test-StringEqual ([string]$existingDefinitions[0].Object.slug) $canonicalPubkey) }
    return [pscustomobject]@{
        Json = $json
        CanonicalPubkey = $canonicalPubkey
        DefinitionWasCreated = $definitionWasCreated
        AlreadyLinked = $unchanged
        RecordCount = $checkRecords.Count
    }
}

function New-ProtectedBackupDirectory {
    param([Parameter(Mandatory = $true)][string]$Path)

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $inheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity.User, 'FullControl', $inheritance, 'None', 'Allow')
    $acl.AddAccessRule($rule)
    [RemoteHermesBuzzOps.NativeMethods]::CreatePrivateDirectory($Path, $acl.GetSecurityDescriptorBinaryForm())
}

function New-ProtectedBackupFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $acl = New-Object System.Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true, $false)
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity.User, 'FullControl', 'Allow')
    $acl.AddAccessRule($rule)
    [RemoteHermesBuzzOps.NativeMethods]::WritePrivateFile($Path, $utf8NoBom.GetBytes($Content), $acl.GetSecurityDescriptorBinaryForm())
}

$liveStorePath = [System.IO.Path]::GetFullPath((Join-Path $env:APPDATA 'xyz.block.buzz.app\agents\managed-agents.json'))
$requestedStorePath = [System.IO.Path]::GetFullPath($StorePath)
if ($OfflineStore -and (-not $PSBoundParameters.ContainsKey('StorePath') -or (Test-StringEqual $requestedStorePath $liveStorePath -IgnoreCase))) {
    throw '-OfflineStore requires an explicit -StorePath that is not the live Buzz agent store'
}
if (-not (Test-Path -LiteralPath $requestedStorePath -PathType Leaf)) { throw "Buzz agent store not found: $requestedStorePath" }
$resolvedStore = (Get-Item -LiteralPath $requestedStorePath).FullName

$expectedVersion = Get-ThreePartVersion -Value $ExpectedBuzzVersion
if ($null -eq $expectedVersion) { throw "Expected Buzz version is invalid: $ExpectedBuzzVersion" }
$actualVersionText = $null
$actualVersion = $null
if (Test-Path -LiteralPath $BuzzExe -PathType Leaf) {
    $actualVersionText = (Get-Item -LiteralPath $BuzzExe).VersionInfo.ProductVersion
    $actualVersion = Get-ThreePartVersion -Value $actualVersionText
}
if ($null -eq $actualVersion -or -not (Test-StringEqual $actualVersion $expectedVersion)) {
    $message = if ($null -eq $actualVersion) { "Cannot confirm Buzz $expectedVersion at $BuzzExe" } else { "Buzz $actualVersion is untested; expected $expectedVersion" }
    if (-not $AllowUntestedBuzzVersion) { throw "$message. Re-audit the schema or pass -AllowUntestedBuzzVersion after explicit approval." }
    Write-Warning "$message. Continuing because the explicit override was supplied."
}
if ($RestartBuzz -and -not (Test-Path -LiteralPath $BuzzExe -PathType Leaf)) { throw "Buzz executable not found: $BuzzExe" }

$liveBuzzProcesses = @(Get-Process -Name 'buzz-desktop' -ErrorAction SilentlyContinue)
if ($Apply -and -not $WhatIfPreference -and $liveBuzzProcesses.Count -gt 0 -and -not $RestartBuzz) {
    throw 'Buzz Desktop is running. Notify the user and use -RestartBuzz for the live store, or close Buzz before operating on an -OfflineStore copy.'
}
if ($RestartBuzz -and $OfflineStore) { throw '-RestartBuzz and -OfflineStore cannot be combined' }

if (-not $Apply) {
    $plan = Get-RepairPlan -Store (Read-BuzzStore -Path $resolvedStore)
    [pscustomobject]@{
        Status = if ($plan.AlreadyLinked) { 'already-linked' } else { 'validated-no-write' }
        DefinitionsCreated = if ($plan.DefinitionWasCreated) { 1 } else { 0 }
        RecordCount = $plan.RecordCount
        PersonaId = $plan.CanonicalPubkey
    }
    return
}

if (-not $PSCmdlet.ShouldProcess($resolvedStore, "Back up and link remote Hermes identity $AgentPubkey to $AgentName")) { return }

$currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$mutexName = 'Global\RemoteHermesBuzzOpsRepair-' + ($currentSid -replace '[^A-Za-z0-9-]', '-')
try {
    $mutex = New-Object System.Threading.Mutex($false, $mutexName)
} catch [System.UnauthorizedAccessException] {
    throw "Cannot open the cross-session repair mutex '$mutexName'; no write performed. Another process may own it with incompatible permissions."
}
$hasMutex = $false
$backupPath = $null
$backupDirectory = $null
$replaceBackupPath = $null
$storeLock = $null
$tempPath = $null
$buzzWasRunning = $false
$writeCompleted = $false
try {
    $hasMutex = $mutex.WaitOne([TimeSpan]::FromSeconds($LockTimeoutSeconds))
    if (-not $hasMutex) { throw 'Another repair is already running; no write performed' }

    $preStopStore = Read-BuzzStore -Path $resolvedStore
    $preStopPlan = Get-RepairPlan -Store $preStopStore
    if ($preStopPlan.AlreadyLinked) {
        [pscustomobject]@{ Status = 'already-linked'; Backup = $null; RecordCount = $preStopPlan.RecordCount; PersonaId = $preStopPlan.CanonicalPubkey }
        return
    }
    $safeName = (($AgentName -replace '[^A-Za-z0-9._-]', '-') | Select-Object -First 1)
    if ($safeName.Length -gt 40) { $safeName = $safeName.Substring(0, 40) }
    $backupDirectory = "$resolvedStore.backup-$safeName-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-ProtectedBackupDirectory -Path $backupDirectory
    $backupPath = Join-Path $backupDirectory 'pre-stop.bak'
    New-ProtectedBackupFile -Path $backupPath -Content $preStopStore.Raw
    if ($preStopStore.Raw -match '"private_key_nsec"\s*:') {
        Write-Warning 'The protected backup contains agent private-key fields. Do not sync or attach it; delete it after verification.'
    }

    if ($RestartBuzz) {
        $buzzProcesses = @(Get-Process -Name 'buzz-desktop' -ErrorAction SilentlyContinue)
        $buzzWasRunning = $buzzProcesses.Count -gt 0
        foreach ($process in $buzzProcesses) { [void]$process.CloseMainWindow() }
        foreach ($process in $buzzProcesses) {
            try { $process.WaitForExit(30000) } catch { }
        }
        $remaining = @(Get-Process -Name 'buzz-desktop' -ErrorAction SilentlyContinue)
        if ($remaining.Count -gt 0) {
            Write-Warning 'Buzz Desktop did not exit within 30 seconds; forcing it closed after the backup was secured.'
            $remaining | Stop-Process -Force
            foreach ($process in $remaining) {
                try { $process.WaitForExit(10000) } catch { }
            }
        }
    }

    try { $stoppedStore = Read-BuzzStore -Path $resolvedStore } catch {
        $parseFailure = $_
        $rejectedPath = Join-Path $backupDirectory ('rejected-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.bak')
        $rejectedRaw = $null
        try { $rejectedRaw = [System.IO.File]::ReadAllText($resolvedStore, $utf8NoBom) } catch { }
        try {
            [System.IO.File]::WriteAllText($resolvedStore, $preStopStore.Raw, $utf8NoBom)
        } catch {
            throw "Buzz left an invalid store and restoration failed. The protected pre-stop backup remains at $backupPath. $($_.Exception.Message)"
        }
        $preservedAt = $null
        if ($null -ne $rejectedRaw) {
            try {
                New-ProtectedBackupFile -Path $rejectedPath -Content $rejectedRaw
                $preservedAt = $rejectedPath
            } catch {
                Write-Warning "The invalid post-stop store could not be preserved securely: $($_.Exception.Message)"
            }
        }
        $preservation = if ($null -ne $preservedAt) { " It was preserved at $preservedAt." } else { '' }
        throw "Buzz left a store this script cannot parse; the protected pre-stop content was restored.$preservation $($parseFailure.Exception.Message)"
    }
    $plan = Get-RepairPlan -Store $stoppedStore
    if ($plan.AlreadyLinked) {
        [pscustomobject]@{ Status = 'already-linked'; Backup = $backupPath; RecordCount = $plan.RecordCount; PersonaId = $plan.CanonicalPubkey }
        return
    }

    $directory = Split-Path -Parent $resolvedStore
    $tempPath = Join-Path $directory ('.managed-agents.' + [Guid]::NewGuid().ToString('N') + '.tmp')
    $replaceBackupPath = Join-Path $backupDirectory ('atomic-rollback-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.bak')
    [System.IO.File]::WriteAllText($tempPath, $plan.Json, $utf8NoBom)
    [void](Read-BuzzStore -Path $tempPath)

    if (@(Get-Process -Name 'buzz-desktop' -ErrorAction SilentlyContinue).Count -gt 0) {
        throw 'Buzz Desktop restarted during repair; no write performed'
    }
    try {
        try {
            $storeLock = [System.IO.File]::Open(
                $resolvedStore,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                [System.IO.FileShare]::Delete
            )
        } catch {
            throw "Could not acquire the exclusive Buzz store lock; no write performed. $($_.Exception.Message)"
        }
        if (@(Get-Process -Name 'buzz-desktop' -ErrorAction SilentlyContinue).Count -gt 0) {
            throw 'Buzz Desktop restarted before the exclusive store lock was acquired; no write performed'
        }
        $reader = [System.IO.StreamReader]::new($storeLock, $utf8NoBom, $true, 4096, $true)
        try { $currentRaw = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if (-not (Test-StringEqual $currentRaw $stoppedStore.Raw)) { throw 'Buzz agent store changed during preparation; no write performed' }

        [System.IO.File]::Replace($tempPath, $resolvedStore, $replaceBackupPath, $true)
        $tempPath = $null
        $writeCompleted = $true
    } finally {
        if ($null -ne $storeLock) { $storeLock.Dispose(); $storeLock = $null }
    }

    $livePlan = Get-RepairPlan -Store (Read-BuzzStore -Path $resolvedStore)
    if (-not $livePlan.AlreadyLinked) { throw 'Post-write verification failed' }
    if (Test-Path -LiteralPath $replaceBackupPath) {
        try {
            Remove-Item -LiteralPath $replaceBackupPath -Force
            $replaceBackupPath = $null
        } catch {
            Write-Warning "The protected transient rollback file could not be removed: $replaceBackupPath"
        }
    }
} finally {
    if ($null -ne $storeLock) { $storeLock.Dispose() }
    if ($null -ne $tempPath -and (Test-Path -LiteralPath $tempPath)) { Remove-Item -LiteralPath $tempPath -Force }
    if ($hasMutex) { [void]$mutex.ReleaseMutex() }
    $mutex.Dispose()
    if ($RestartBuzz -and $buzzWasRunning) {
        try {
            Start-Process -FilePath $BuzzExe
            Start-Sleep -Seconds 6
        } catch {
            Write-Warning "Buzz Desktop could not be restarted: $($_.Exception.Message)"
        }
    }
}

[pscustomobject]@{
    Status = if ($writeCompleted) { 'linked' } else { 'not-written' }
    Backup = $backupPath
    TransientRollbackBackup = $replaceBackupPath
    RecordCount = $livePlan.RecordCount
    PersonaId = $livePlan.CanonicalPubkey
    BuzzRunning = if ($RestartBuzz -and $buzzWasRunning) { @(Get-Process -Name 'buzz-desktop' -ErrorAction SilentlyContinue).Count -gt 0 } else { $null }
}
