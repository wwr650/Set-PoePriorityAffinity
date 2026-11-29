$ErrorActionPreference = 'Stop'
$src = 'f:\github_project\Set-PoePriorityAffinity\PoePriorityGui.ps1'
$exe = 'f:\github_project\Set-PoePriorityAffinity\PoePriorityGui.exe'

# ensure UTF-8 BOM on the source before compiling
$c = Get-Content -Raw -Encoding UTF8 $src
$enc = New-Object System.Text.UTF8Encoding($true)
[System.IO.File]::WriteAllText($src, $c, $enc)

Import-Module ps2exe

if (Test-Path $exe) { Remove-Item $exe -Force }

Invoke-ps2exe -inputFile $src -outputFile $exe `
    -noConsole -STA -requireAdmin `
    -title    'POE Priority / Affinity Tool' `
    -description 'Set PathOfExile process priority and CPU affinity' `
    -company  'POE2-TOOL' `
    -product  'POE Priority / Affinity Tool' `
    -copyright 'POE2-TOOL' `
    -version  '1.1.0.0'

if (Test-Path $exe) {
    $len = (Get-Item $exe).Length
    Write-Output ('EXE_OK bytes=' + $len)
} else {
    Write-Output 'EXE_FAIL'
    exit 1
}
