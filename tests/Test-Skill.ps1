[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$skillRoot = Join-Path $repoRoot 'remote-hermes-buzz-ops'
$repairScript = Join-Path $skillRoot 'scripts\repair-buzz-hermes-definition.ps1'
$auditScript = Join-Path $skillRoot 'scripts\audit-buzz-hermes-agents.ps1'
$fixture = Join-Path $PSScriptRoot 'fixtures\orphaned-agent.json'
$engine = if ($PSVersionTable.PSEdition -eq 'Core') { (Get-Command pwsh.exe -ErrorAction Stop).Source } else { (Get-Command powershell.exe -ErrorAction Stop).Source }
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$agentKey = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
$templateKey = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "ASSERTION FAILED: $Message" }
}

function Run-ChildPowerShell {
    param([string[]]$Arguments, [int]$ExpectedExitCode)
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $engine @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($exitCode -ne $ExpectedExitCode) {
        throw "Child PowerShell exit code $exitCode, expected $ExpectedExitCode.`n$($output -join "`n")"
    }
    return @($output)
}

function New-TestStore {
    param([Parameter(Mandatory = $true)][string]$Name)
    $path = Join-Path $tempRoot ($Name + '.json')
    Copy-Item -LiteralPath $fixture -Destination $path
    return $path
}

function Read-Records {
    param([Parameter(Mandatory = $true)][string]$Path)
    $parsed = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Path, $utf8NoBom))
    return @(foreach ($record in $parsed) { $record })
}

function Write-Records {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Records)
    [System.IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject @($Records) -Depth 50), $utf8NoBom)
}

function Get-BaseRepairArgs {
    param([Parameter(Mandatory = $true)][string]$Store)
    return @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $repairScript,
        '-AgentName', 'Remote-Hermes', '-AgentPubkey', $agentKey,
        '-StorePath', $Store, '-BuzzExe', (Join-Path $tempRoot 'missing-buzz.exe'),
        '-AllowUntestedBuzzVersion', '-OfflineStore'
    )
}

function Run-AuditJson {
    param([Parameter(Mandatory = $true)][string]$Store, [int]$ExpectedExitCode, [switch]$ShowFullPubkey)
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $auditScript, '-StorePath', $Store, '-OutputFormat', 'Json')
    if ($ShowFullPubkey) { $arguments += '-ShowFullPubkey' }
    $output = Run-ChildPowerShell -Arguments $arguments -ExpectedExitCode $ExpectedExitCode
    return [pscustomobject]@{ Raw = ($output -join "`n"); Object = ConvertFrom-Json -InputObject ($output -join "`n") }
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('remote-hermes-buzz-ops-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot | Out-Null

try {
    $skillContent = [System.IO.File]::ReadAllText((Join-Path $skillRoot 'SKILL.md'), $utf8NoBom)
    Assert-True ($skillContent -match '(?s)^---\s+name:\s+remote-hermes-buzz-ops\s+description:.+?\s+---') 'SKILL.md frontmatter is missing or malformed'
    $repairContent = [System.IO.File]::ReadAllText($repairScript, $utf8NoBom)
    Assert-True ($repairContent.Contains("'Global\RemoteHermesBuzzOpsRepair-'")) 'repair mutex must span Windows sessions'
    Assert-True (-not ($repairContent -match 'File\]::Replace\([^\r\n]+\$backupPath')) 'atomic replacement must not overwrite the pre-stop backup'

    $gitSegment = [System.IO.Path]::DirectorySeparatorChar + '.git' + [System.IO.Path]::DirectorySeparatorChar
    $allText = (Get-ChildItem -LiteralPath $repoRoot -File -Recurse | Where-Object { -not $_.FullName.Contains($gitSegment) } | ForEach-Object {
        [System.IO.File]::ReadAllText($_.FullName, $utf8NoBom)
    }) -join "`n"
    if (-not [string]::IsNullOrWhiteSpace($env:RHBO_PRIVATE_MARKERS) -and (Test-Path -LiteralPath $env:RHBO_PRIVATE_MARKERS -PathType Leaf)) {
        foreach ($marker in (Get-Content -LiteralPath $env:RHBO_PRIVATE_MARKERS | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            Assert-True (-not $allText.Contains($marker)) 'private deployment marker found'
        }
    }
    Assert-True ($allText -notmatch 'nsec1[023456789acdefghjklmnpqrstuvwxyz]{20,}') 'Nostr private key pattern found'
    Assert-True ($allText -notmatch 'BUZZ_PRIVATE_KEY\s*=\s*[^<\s]') 'assigned Buzz private key found'

    $versionStore = New-TestStore -Name 'version-guard'
    $versionBefore = [System.IO.File]::ReadAllText($versionStore, $utf8NoBom)
    $versionArgs = Get-BaseRepairArgs -Store $versionStore
    $versionArgs = @($versionArgs | Where-Object { $_ -ne '-AllowUntestedBuzzVersion' }) + '-Apply'
    $versionFailure = Run-ChildPowerShell -Arguments $versionArgs -ExpectedExitCode 1
    Assert-True (($versionFailure -join "`n") -match 'Cannot confirm Buzz') 'missing executable must fail the version guard'
    Assert-True (([System.IO.File]::ReadAllText($versionStore, $utf8NoBom)) -ceq $versionBefore) 'version refusal must preserve the store byte-for-byte'

    $wrongVersionStore = New-TestStore -Name 'wrong-version'
    $wrongVersionArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $repairScript,
        '-AgentName', 'Remote-Hermes', '-AgentPubkey', $agentKey,
        '-StorePath', $wrongVersionStore, '-BuzzExe', $engine,
        '-ExpectedBuzzVersion', '0.0.0', '-OfflineStore', '-Apply'
    )
    $wrongVersion = Run-ChildPowerShell -Arguments $wrongVersionArgs -ExpectedExitCode 1
    Assert-True (($wrongVersion -join "`n") -match 'untested') 'mismatched executable version must fail closed'

    $dryRunStore = New-TestStore -Name 'dry-run'
    $dryRunBefore = [System.IO.File]::ReadAllText($dryRunStore, $utf8NoBom)
    $dryRun = Run-ChildPowerShell -Arguments (Get-BaseRepairArgs -Store $dryRunStore) -ExpectedExitCode 0
    Assert-True (($dryRun -join "`n") -match 'validated-no-write') 'dry run must report successful validation'
    Assert-True (([System.IO.File]::ReadAllText($dryRunStore, $utf8NoBom)) -ceq $dryRunBefore) 'dry run must not change the store'
    Assert-True (@(Get-ChildItem -LiteralPath $tempRoot -Filter 'dry-run.json.backup-*' -Directory).Count -eq 0) 'dry run must not create a backup'

    $offlineDefaultArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $repairScript,
        '-AgentName', 'Remote-Hermes', '-AgentPubkey', $agentKey,
        '-OfflineStore', '-AllowUntestedBuzzVersion'
    )
    $offlineDefaultFailure = Run-ChildPowerShell -Arguments $offlineDefaultArgs -ExpectedExitCode 1
    Assert-True (($offlineDefaultFailure -join "`n") -match 'requires an explicit -StorePath') 'OfflineStore must not accept the default live store'

    $missingDefinitionStore = New-TestStore -Name 'missing-definition-with-matching-persona'
    $missingDefinitionRecords = Read-Records -Path $missingDefinitionStore
    $missingDefinitionRecords[1].persona_id = $agentKey
    Write-Records -Path $missingDefinitionStore -Records $missingDefinitionRecords
    $missingDefinitionArgs = (Get-BaseRepairArgs -Store $missingDefinitionStore) + '-Apply'
    [void](Run-ChildPowerShell -Arguments $missingDefinitionArgs -ExpectedExitCode 0)
    $missingDefinitionAfter = Read-Records -Path $missingDefinitionStore
    Assert-True (@($missingDefinitionAfter | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.pubkey) -and $_.slug -ceq $agentKey }).Count -eq 1) 'matching persona_id without a definition must still create the missing definition'
    [void](Run-AuditJson -Store $missingDefinitionStore -ExpectedExitCode 0 -ShowFullPubkey)

    $whatIfStore = New-TestStore -Name 'what-if'
    $whatIfBefore = [System.IO.File]::ReadAllText($whatIfStore, $utf8NoBom)
    $whatIfArgs = (Get-BaseRepairArgs -Store $whatIfStore) + @('-Apply', '-WhatIf')
    [void](Run-ChildPowerShell -Arguments $whatIfArgs -ExpectedExitCode 0)
    Assert-True (([System.IO.File]::ReadAllText($whatIfStore, $utf8NoBom)) -ceq $whatIfBefore) 'WhatIf must not change the store'

    $lockedStore = New-TestStore -Name 'concurrent-open-store'
    $lockedBefore = [System.IO.File]::ReadAllText($lockedStore, $utf8NoBom)
    $lockReady = Join-Path $tempRoot 'concurrent-open-store.ready'
    $holder = Start-Job -ScriptBlock {
        param($Path, $ReadyPath)
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            [System.IO.File]::WriteAllText($ReadyPath, 'ready')
            Start-Sleep -Seconds 20
        } finally {
            $stream.Dispose()
        }
    } -ArgumentList $lockedStore, $lockReady
    try {
        $lockDeadline = (Get-Date).AddSeconds(5)
        while (-not (Test-Path -LiteralPath $lockReady) -and (Get-Date) -lt $lockDeadline) { Start-Sleep -Milliseconds 50 }
        Assert-True (Test-Path -LiteralPath $lockReady) 'concurrent-store holder did not become ready'
        $lockedFailure = Run-ChildPowerShell -Arguments ((Get-BaseRepairArgs -Store $lockedStore) + '-Apply') -ExpectedExitCode 1
        Assert-True (($lockedFailure -join "`n") -match 'exclusive Buzz store lock') "repair must fail closed when another process has the store open. Output: $($lockedFailure -join ' | ')"
        Assert-True (([System.IO.File]::ReadAllText($lockedStore, $utf8NoBom)) -ceq $lockedBefore) 'lock refusal must preserve the store byte-for-byte'
    } finally {
        Stop-Job -Job $holder -ErrorAction SilentlyContinue
        Remove-Job -Job $holder -Force -ErrorAction SilentlyContinue
    }

    $store = New-TestStore -Name 'main-repair'
    $recordsWithCollision = Read-Records -Path $store
    $sameName = ($recordsWithCollision[0] | ConvertTo-Json -Depth 50) | ConvertFrom-Json
    $sameName.slug = 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
    $sameName.name = 'Remote-Hermes'
    $sameName.display_name = 'Remote-Hermes'
    Write-Records -Path $store -Records @($recordsWithCollision + $sameName)
    $beforeRaw = [System.IO.File]::ReadAllText($store, $utf8NoBom)
    $before = Read-Records -Path $store
    $beforeInstance = @($before | Where-Object { [string]::Equals([string]$_.pubkey, $agentKey, [System.StringComparison]::Ordinal) })[0]
    $beforeAuth = $beforeInstance.auth_tag
    $beforeRelay = $beforeInstance.relay_url
    $beforeBackend = $beforeInstance.backend | ConvertTo-Json -Depth 20 -Compress

    $auditBefore = Run-AuditJson -Store $store -ExpectedExitCode 2 -ShowFullPubkey
    Assert-True ($auditBefore.Object.Agents[0].Status -eq 'configuration-missing') 'audit must report the missing configuration structurally'

    $repairArgs = (Get-BaseRepairArgs -Store $store) + @('-TemplateSlug', $templateKey, '-Apply')
    $repairOutput = Run-ChildPowerShell -Arguments $repairArgs -ExpectedExitCode 0
    Assert-True (($repairOutput -join "`n") -match 'linked') 'repair must report a linked result'

    $after = Read-Records -Path $store
    $definitions = @($after | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.pubkey) -and [string]::Equals([string]$_.slug, $agentKey, [System.StringComparison]::Ordinal) })
    $instances = @($after | Where-Object { [string]::Equals([string]$_.pubkey, $agentKey, [System.StringComparison]::Ordinal) })
    Assert-True ($after.Count -eq ($before.Count + 1)) 'repair must add exactly one record'
    Assert-True ($definitions.Count -eq 1) 'one exact keyless definition is required'
    Assert-True ($instances.Count -eq 1) 'one exact provider instance is required'
    Assert-True ([string]::Equals([string]$instances[0].persona_id, $agentKey, [System.StringComparison]::Ordinal)) 'instance persona_id must exactly match the definition slug'
    Assert-True ($instances[0].backend.type -eq 'provider') 'provider backend must be preserved'
    Assert-True ($instances[0].auth_tag -eq $beforeAuth) 'auth tag must be preserved'
    Assert-True ($instances[0].relay_url -eq $beforeRelay) 'relay URL must be preserved'
    Assert-True (($instances[0].backend | ConvertTo-Json -Depth 20 -Compress) -eq $beforeBackend) 'provider config must be preserved'
    Assert-True (@($after | Where-Object { $_.slug -eq $templateKey }).Count -eq 1) 'source template must survive'
    Assert-True (@($after | Where-Object { $_.slug -eq $sameName.slug }).Count -eq 1) 'same-name unrelated definition must survive'
    Assert-True (-not ($definitions[0].PSObject.Properties.Name -contains 'private_key_nsec')) 'definition must not contain a private-key field'
    Assert-True (-not ($instances[0].PSObject.Properties.Name -contains 'private_key_nsec')) 'instance must not contain a private-key field'
    Assert-True (-not ($definitions[0].PSObject.Properties.Name -contains 'model')) 'repair must not invent schema fields absent from the template'

    $backupDirectories = @(Get-ChildItem -LiteralPath $tempRoot -Filter 'main-repair.json.backup-*' -Directory)
    Assert-True ($backupDirectories.Count -eq 1) 'first repair must create one private backup directory'
    $backup = Join-Path $backupDirectories[0].FullName 'pre-stop.bak'
    Assert-True (([System.IO.File]::ReadAllText($backup, $utf8NoBom)) -ceq $beforeRaw) 'backup must contain the exact pre-repair bytes'
    Assert-True ((Get-Acl -LiteralPath $backupDirectories[0].FullName).AreAccessRulesProtected) 'backup directory ACL inheritance must be disabled'
    Assert-True ((Get-Acl -LiteralPath $backup).AreAccessRulesProtected) 'backup file ACL inheritance must be disabled'
    Assert-True (@(Get-ChildItem -LiteralPath $backupDirectories[0].FullName -Filter 'atomic-rollback-*.bak' -File).Count -eq 0) 'successful repair must remove the transient replacement backup'

    $auditAfter = Run-AuditJson -Store $store -ExpectedExitCode 0 -ShowFullPubkey
    Assert-True ($auditAfter.Object.Agents[0].Status -eq 'linked') 'repaired fixture must pass the audit'
    $redactedAudit = Run-AuditJson -Store $store -ExpectedExitCode 0
    Assert-True (-not $redactedAudit.Raw.Contains($agentKey)) 'default audit JSON must redact pubkey, persona_id, and slugs'

    $definitionSecretStore = Join-Path $tempRoot 'definition-private-key.json'
    Copy-Item -LiteralPath $store -Destination $definitionSecretStore
    $definitionSecretRecords = Read-Records -Path $definitionSecretStore
    $linkedDefinition = @($definitionSecretRecords | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.pubkey) -and $_.slug -ceq $agentKey })[0]
    $linkedDefinition | Add-Member -NotePropertyName private_key_nsec -NotePropertyValue 'fixture-only-secret'
    Write-Records -Path $definitionSecretStore -Records $definitionSecretRecords
    $definitionSecretAudit = Run-AuditJson -Store $definitionSecretStore -ExpectedExitCode 2
    Assert-True ($definitionSecretAudit.Object.ProblemCount -ge 1) 'definition private-key fields must count as audit problems'
    Assert-True (@($definitionSecretAudit.Object.Definitions | Where-Object { $_.Status -eq 'private-key-field-present' }).Count -eq 1) 'audit must identify a private-key-bearing definition without printing the key'

    $secondRepair = Run-ChildPowerShell -Arguments $repairArgs -ExpectedExitCode 0
    Assert-True (($secondRepair -join "`n") -match 'already-linked') 'second repair must be idempotent'
    Assert-True (@(Get-ChildItem -LiteralPath $tempRoot -Filter 'main-repair.json.backup-*' -Directory).Count -eq 1) 'idempotent repair must not create another backup'

    $privateKeyStore = New-TestStore -Name 'private-key-template'
    $privateKeyRecords = Read-Records -Path $privateKeyStore
    $privateKeyRecords[0] | Add-Member -NotePropertyName private_key_nsec -NotePropertyValue 'fixture-only-secret'
    Write-Records -Path $privateKeyStore -Records $privateKeyRecords
    $privateKeyBefore = [System.IO.File]::ReadAllText($privateKeyStore, $utf8NoBom)
    $privateKeyFailure = Run-ChildPowerShell -Arguments (Get-BaseRepairArgs -Store $privateKeyStore) -ExpectedExitCode 1
    Assert-True (($privateKeyFailure -join "`n") -match 'private_key_nsec') 'private-key-bearing template must be rejected'
    Assert-True (([System.IO.File]::ReadAllText($privateKeyStore, $utf8NoBom)) -ceq $privateKeyBefore) 'private-key refusal must preserve the store'

    $duplicateDefinitionStore = New-TestStore -Name 'duplicate-definitions'
    $duplicateDefinitionRecords = Read-Records -Path $duplicateDefinitionStore
    $definitionOne = ($duplicateDefinitionRecords[0] | ConvertTo-Json -Depth 50) | ConvertFrom-Json
    $definitionTwo = ($duplicateDefinitionRecords[0] | ConvertTo-Json -Depth 50) | ConvertFrom-Json
    $definitionOne.slug = $agentKey
    $definitionTwo.slug = $agentKey.ToUpperInvariant()
    Write-Records -Path $duplicateDefinitionStore -Records @($duplicateDefinitionRecords + $definitionOne + $definitionTwo)
    $duplicateDefinitionFailure = Run-ChildPowerShell -Arguments (Get-BaseRepairArgs -Store $duplicateDefinitionStore) -ExpectedExitCode 1
    Assert-True (($duplicateDefinitionFailure -join "`n") -match 'Multiple definitions') 'duplicate definitions must fail closed'

    $noTemplateStore = New-TestStore -Name 'no-template'
    $noTemplateRecords = Read-Records -Path $noTemplateStore
    Write-Records -Path $noTemplateStore -Records @($noTemplateRecords | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.pubkey) })
    $noTemplateFailure = Run-ChildPowerShell -Arguments (Get-BaseRepairArgs -Store $noTemplateStore) -ExpectedExitCode 1
    Assert-True (($noTemplateFailure -join "`n") -match 'found 0') 'missing template must fail closed'

    $duplicateInstanceStore = New-TestStore -Name 'duplicate-instances'
    $duplicateInstanceRecords = Read-Records -Path $duplicateInstanceStore
    $duplicateInstance = ($duplicateInstanceRecords[1] | ConvertTo-Json -Depth 50) | ConvertFrom-Json
    $duplicateInstance.name = 'Second-Remote-Hermes'
    Write-Records -Path $duplicateInstanceStore -Records @($duplicateInstanceRecords + $duplicateInstance)
    $duplicateInstanceFailure = Run-ChildPowerShell -Arguments (Get-BaseRepairArgs -Store $duplicateInstanceStore) -ExpectedExitCode 1
    Assert-True (($duplicateInstanceFailure -join "`n") -match 'found 2') 'duplicate instances must fail repair'
    $duplicateAudit = Run-AuditJson -Store $duplicateInstanceStore -ExpectedExitCode 2 -ShowFullPubkey
    Assert-True (@($duplicateAudit.Object.Agents | Where-Object { $_.Status -eq 'duplicate-instances' }).Count -eq 2) 'audit must flag both duplicate instances'

    $caseStore = New-TestStore -Name 'case-normalization'
    $caseRecords = Read-Records -Path $caseStore
    $caseRecords[1].pubkey = $agentKey.ToUpperInvariant()
    Write-Records -Path $caseStore -Records $caseRecords
    $caseArgs = (Get-BaseRepairArgs -Store $caseStore) + @('-Apply')
    [void](Run-ChildPowerShell -Arguments $caseArgs -ExpectedExitCode 0)
    $caseAfter = Read-Records -Path $caseStore
    $caseInstance = @($caseAfter | Where-Object { $_.pubkey -eq $agentKey })[0]
    $caseDefinition = @($caseAfter | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.pubkey) -and $_.slug -ceq $caseInstance.pubkey })
    Assert-True ($caseDefinition.Count -eq 1) 'repair must preserve the stored pubkey casing and link exactly'
    Assert-True ($caseInstance.persona_id -ceq $caseInstance.pubkey) 'persona_id must exactly match stored pubkey casing'
    [void](Run-AuditJson -Store $caseStore -ExpectedExitCode 0 -ShowFullPubkey)

    $emptyStore = Join-Path $tempRoot 'empty.json'
    [System.IO.File]::WriteAllText($emptyStore, '', $utf8NoBom)
    $emptyAudit = Run-ChildPowerShell -Arguments @('-NoProfile', '-File', $auditScript, '-StorePath', $emptyStore) -ExpectedExitCode 1
    Assert-True (($emptyAudit -join "`n") -match 'store is empty') 'empty store must produce a clear error'
    $malformedStore = Join-Path $tempRoot 'malformed.json'
    [System.IO.File]::WriteAllText($malformedStore, '[{', $utf8NoBom)
    $malformedAudit = Run-ChildPowerShell -Arguments @('-NoProfile', '-File', $auditScript, '-StorePath', $malformedStore) -ExpectedExitCode 1
    Assert-True (($malformedAudit -join "`n") -match 'invalid JSON') 'malformed store must produce a clear error'

    foreach ($invalidTopLevel in @('{}', '1', '"value"')) {
        $nonArrayStore = Join-Path $tempRoot ('non-array-' + [Guid]::NewGuid().ToString('N') + '.json')
        [System.IO.File]::WriteAllText($nonArrayStore, $invalidTopLevel, $utf8NoBom)
        $nonArrayAudit = Run-ChildPowerShell -Arguments @('-NoProfile', '-File', $auditScript, '-StorePath', $nonArrayStore) -ExpectedExitCode 1
        Assert-True (($nonArrayAudit -join "`n") -match 'top-level JSON array') 'audit must reject every non-array top-level JSON value'
    }

    $emptyIdentityStore = New-TestStore -Name 'empty-identities'
    $emptyIdentityRecords = Read-Records -Path $emptyIdentityStore
    $emptyIdentityRecords[0].slug = $null
    $emptyIdentityRecords[1].persona_id = $null
    Write-Records -Path $emptyIdentityStore -Records $emptyIdentityRecords
    $emptyIdentityAudit = Run-AuditJson -Store $emptyIdentityStore -ExpectedExitCode 2
    Assert-True ($emptyIdentityAudit.Object.Agents[0].Status -eq 'configuration-missing') 'empty persona_id and slug must not be treated as a link'

    "PASS ($($PSVersionTable.PSVersion)): frontmatter, disclosure scan, closed version guard, dry-run, OfflineStore guard, missing-definition repair, WhatIf, repair invariants, protected pre-stop backup, structured audit, definition-key detection, redaction, idempotence, and negative cases"
} finally {
    $resolvedTemp = [System.IO.Path]::GetFullPath($tempRoot)
    $systemTemp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if (-not $resolvedTemp.StartsWith($systemTemp, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing cleanup outside the system temp directory: $resolvedTemp"
    }
    if (Test-Path -LiteralPath $resolvedTemp) { Remove-Item -LiteralPath $resolvedTemp -Recurse -Force }
}

$global:LASTEXITCODE = 0
