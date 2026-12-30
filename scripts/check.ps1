param([switch]$IncludeNative)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location -LiteralPath $projectRoot
try {
    $logDir = Join-Path $projectRoot 'work\validation'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $checks = @(
        @{ Name='version'; Program='moon'; Arguments=@('version','--all') },
        @{ Name='identity'; Program='python'; Arguments=@('scripts/check_identity.py') },
        @{ Name='oracle'; Program='python'; Arguments=@('scripts/generate_oracle.py','--check') },
        @{ Name='format'; Program='moon'; Arguments=@('fmt','--check') },
        @{ Name='interface'; Program='moon'; Arguments=@('info') }
    )
    $backends = @('wasm','wasm-gc','js')
    if ($IncludeNative) { $backends += 'native' }
    foreach ($mode in @('debug','release')) {
        $checks += @{ Name="check-all-$mode"; Program='moon'; Arguments=@('check','--target','all','--deny-warn',"--$mode") }
        foreach ($backend in $backends) {
            foreach ($action in @('build','test')) {
                $checks += @{ Name="$action-$backend-$mode"; Program='moon'; Arguments=@($action,'--target',$backend,'--deny-warn',"--$mode") }
            }
        }
    }
    foreach ($example in @('cmd/main','examples/predicates','examples/regions','examples/dynamic_index','examples/service_area')) {
        $checks += @{ Name=('run-' + $example.Replace('/','-')); Program='moon'; Arguments=@('run',$example,'--target','js') }
    }
    $checks += @{ Name='consumer'; Program='python'; Arguments=@('scripts/check_consumer.py') }
    $checks += @{ Name='workflow-contract'; Program='python'; Arguments=@('scripts/check_workflow_contract.py') }
    $checks += @{ Name='exact-ids'; Program='python'; Arguments=@('scripts/check_exact_ids.py') }
    $checks += @{ Name='atomic-edits'; Program='python'; Arguments=@('scripts/check_atomic_edits.py') }
    $checks += @{ Name='request-files'; Program='python'; Arguments=@('scripts/check_request_files.py') }
    $checks += @{ Name='service-change'; Program='python'; Arguments=@('scripts/check_service_change.py') }
    $checks += @{ Name='moments'; Program='python'; Arguments=@('scripts/check_moments.py') }
    $checks += @{ Name='portable'; Program='python'; Arguments=@('scripts/build_portable.py') }
    $results = @()
    foreach ($check in $checks) {
        $program = $check.Program
        $arguments = $check.Arguments
        Write-Output ('> ' + $program + ' ' + ($arguments -join ' '))
        Get-Command $program -ErrorAction Stop | Out-Null
        $savedErrorPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = & $program @arguments 2>&1 | ForEach-Object { $_.ToString() }
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $savedErrorPreference
        }
        $output | Out-File -LiteralPath (Join-Path $logDir ($check.Name + '.log')) -Encoding utf8
        $output | Write-Output
        if ($check.Name -eq 'version' -and -not ($output -match '^moonc v1\.0\.0-rc3\+59b6157b9 ')) {
            throw 'Expected MoonBit 1.0.0-rc3+59b6157b9.'
        }
        $results += [pscustomobject]@{ check=$check.Name; command=($program + ' ' + ($arguments -join ' ')); exit_code=$exitCode }
        if ($exitCode -ne 0) {
            $results | ConvertTo-Json | Out-File -LiteralPath (Join-Path $logDir 'results.json') -Encoding utf8
            throw "Check failed: $($check.Name) (exit $exitCode)"
        }
    }
    $results | ConvertTo-Json | Out-File -LiteralPath (Join-Path $logDir 'results.json') -Encoding utf8
    if (-not $IncludeNative) { Write-Output 'Native runtime was not requested; add -IncludeNative on a machine with the required compiler.' }
} finally {
    Pop-Location
}
