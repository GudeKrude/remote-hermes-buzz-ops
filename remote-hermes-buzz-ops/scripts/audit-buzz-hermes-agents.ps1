[CmdletBinding()]
param(
    [string]$StorePath = (Join-Path $env:APPDATA 'xyz.block.buzz.app\agents\managed-agents.json'),
    [switch]$ShowFullPubkey,
    [ValidateSet('Table', 'Json')]
    [string]$OutputFormat = 'Table'
)

$ErrorActionPreference = 'Stop'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Test-OrdinalEqual {
    param([AllowNull()][string]$Left, [AllowNull()][string]$Right)
    return [string]::Equals($Left, $Right, [System.StringComparison]::Ordinal)
}

function Format-Identity {
    param([AllowNull()][string]$Value)
    if ($ShowFullPubkey -or [string]::IsNullOrWhiteSpace($Value) -or $Value.Length -le 12) { return $Value }
    return $Value.Substring(0, 12) + '...'
}

if (-not (Test-Path -LiteralPath $StorePath -PathType Leaf)) { throw "Buzz agent store not found: $StorePath" }
$raw = [System.IO.File]::ReadAllText($StorePath, $utf8NoBom)
if ([string]::IsNullOrWhiteSpace($raw)) { throw 'Buzz agent store is empty' }
$trimmed = $raw.Trim()
if ($trimmed.Length -lt 1 -or $trimmed[0] -ne '[') {
    throw 'Buzz agent store must be a top-level JSON array'
}
try {
    $parsedRecords = ConvertFrom-Json -InputObject $raw
    $records = @(foreach ($record in $parsedRecords) { $record })
} catch { throw "Buzz agent store is invalid JSON: $($_.Exception.Message)" }
if ($records.Count -eq 0) { throw 'Buzz agent store contains no agent records' }

$definitions = @(foreach ($record in $records) {
    if ([string]::IsNullOrWhiteSpace([string]$record.pubkey) -and (Test-OrdinalEqual ([string]$record.runtime) 'hermes')) { $record }
})
$instances = @(foreach ($record in $records) {
    if (-not [string]::IsNullOrWhiteSpace([string]$record.pubkey) -and (Test-OrdinalEqual ([string]$record.runtime) 'hermes')) { $record }
})

$instanceGroups = @($instances | Group-Object { ([string]$_.pubkey).ToLowerInvariant() })
$duplicateKeys = @($instanceGroups | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
$results = @(foreach ($instance in $instances) {
    $matchingDefinitions = @(foreach ($definition in $definitions) {
        $definitionSlug = [string]$definition.slug
        $instancePersona = [string]$instance.persona_id
        if (-not [string]::IsNullOrWhiteSpace($definitionSlug) -and
            -not [string]::IsNullOrWhiteSpace($instancePersona) -and
            (Test-OrdinalEqual $definitionSlug $instancePersona)) { $definition }
    })
    $isDuplicateInstance = $duplicateKeys -contains ([string]$instance.pubkey).ToLowerInvariant()
    [pscustomobject]@{
        Name = $instance.name
        Status = if ($isDuplicateInstance) { 'duplicate-instances' } elseif ($matchingDefinitions.Count -eq 1) { 'linked' } elseif ($matchingDefinitions.Count -eq 0) { 'configuration-missing' } else { 'duplicate-definitions' }
        MatchingDefinitions = $matchingDefinitions.Count
        Backend = $instance.backend.type
        PersonaId = Format-Identity ([string]$instance.persona_id)
        Pubkey = Format-Identity ([string]$instance.pubkey)
        PrivateKeyFieldPresent = $instance.PSObject.Properties.Name -contains 'private_key_nsec'
    }
})

$definitionResults = @(foreach ($definition in $definitions) {
    $uses = @(foreach ($instance in $instances) {
        $instancePersona = [string]$instance.persona_id
        $definitionSlug = [string]$definition.slug
        if (-not [string]::IsNullOrWhiteSpace($instancePersona) -and
            -not [string]::IsNullOrWhiteSpace($definitionSlug) -and
            (Test-OrdinalEqual $instancePersona $definitionSlug)) { $instance }
    })
    $hasPrivateKey = $definition.PSObject.Properties.Name -contains 'private_key_nsec'
    [pscustomobject]@{
        Name = $definition.name
        Slug = Format-Identity ([string]$definition.slug)
        Status = if ($hasPrivateKey) { 'private-key-field-present' } elseif ($uses.Count -eq 0) { 'unused-definition' } else { 'linked-definition' }
        PrivateKeyFieldPresent = $hasPrivateKey
    }
})
$orphanDefinitions = @($definitionResults | Where-Object { $_.Status -eq 'unused-definition' })

$agentProblems = @($results | Where-Object { $_.Status -ne 'linked' -or $_.PrivateKeyFieldPresent })
$definitionProblems = @($definitionResults | Where-Object { $_.PrivateKeyFieldPresent })
$problemCount = $agentProblems.Count + $definitionProblems.Count
if ($OutputFormat -eq 'Json') {
    [pscustomobject]@{
        Agents = $results
        Definitions = $definitionResults
        OrphanDefinitions = $orphanDefinitions
        ProblemCount = $problemCount
    } | ConvertTo-Json -Depth 20
} else {
    $results | Sort-Object Name, Pubkey | Format-Table -AutoSize | Out-String -Width 4096 | Write-Output
    if ($orphanDefinitions.Count -gt 0) {
        'Unused Hermes definitions:'
        $orphanDefinitions | Sort-Object Name, Slug | Format-Table -AutoSize | Out-String -Width 4096 | Write-Output
    }
}

if ($problemCount -gt 0) { exit 2 }
exit 0
