param([string]$Unity, [switch]$Servir)

$ErrorActionPreference = 'Stop'
$source = 'https://github.com/Pipa-Verso/Pipa-Verso.git'
$revision = '51ad39740dd360bd40178168dc8d2ba8c41e04ff'
$projectFolder = 'Pipa-Verse/PipaVerse-Unity63'
$version = '6000.3.25f1'
if (-not $Unity) { $Unity = Join-Path $env:ProgramFiles "Unity\Hub\Editor\$version\Editor\Unity.exe" }
if (-not (Test-Path -LiteralPath $Unity -PathType Leaf)) { throw "Unity $version nao encontrado. Informe -Unity com o caminho de Unity.exe." }
$Unity = (Resolve-Path -LiteralPath $Unity).Path
$webgl = Join-Path (Split-Path -Parent $Unity) 'Data\PlaybackEngines\WebGLSupport'
if (-not (Test-Path -LiteralPath $webgl)) { throw "Instale o modulo Web Build Support no Unity Hub para o Unity $version." }
Get-Command git -ErrorAction Stop | Out-Null
if ($Servir) { Get-Command py -ErrorAction Stop | Out-Null }

function Invoke-Git {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw "Git retornou $LASTEXITCODE. Verifique o acesso ao repositorio privado." }
}

$work = Join-Path $PSScriptRoot ('teste-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$checkout = Join-Path $work 'fonte'
$project = Join-Path $checkout $projectFolder
$output = Join-Path $work 'Web'
$log = Join-Path $work 'Unity-Web.log'
New-Item -ItemType Directory -Path $work | Out-Null

Invoke-Git init $checkout
Invoke-Git -C $checkout remote add origin $source
Invoke-Git -C $checkout config remote.origin.promisor true
Invoke-Git -C $checkout config remote.origin.partialclonefilter blob:none
Invoke-Git -C $checkout sparse-checkout set $projectFolder
Invoke-Git -C $checkout fetch --depth=1 --filter=blob:none origin $revision
Invoke-Git -C $checkout checkout --detach FETCH_HEAD

$manifest = Join-Path $checkout 'ARQUIVOS_GRANDES_PARTES.txt'
foreach ($line in Get-Content -LiteralPath $manifest -Encoding UTF8) {
    if (-not $line.StartsWith("$projectFolder/", [StringComparison]::Ordinal)) { continue }
    $path, $count, $checksum = $line.Split([char]9)
    $asset = Join-Path $checkout $path
    $parts = @(for ($i = 0; $i -lt [int]$count; $i++) { '{0}.parte{1:D3}' -f $asset, $i })
    $temp = "$asset.reunindo"
    $stream = [IO.File]::Create($temp)
    try {
        foreach ($part in $parts) {
            $inputStream = [IO.File]::OpenRead($part)
            try { $inputStream.CopyTo($stream) } finally { $inputStream.Dispose() }
        }
    } finally { $stream.Dispose() }
    if ((Get-FileHash -LiteralPath $temp -Algorithm MD5).Hash -ne $checksum.Trim()) {
        throw "Arquivo dividido corrompido: $path"
    }
    Move-Item -LiteralPath $temp -Destination $asset -Force
    Remove-Item -LiteralPath $parts
}

$editorFolder = Join-Path $project 'Assets\TesteWebNandeo\Editor'
New-Item -ItemType Directory -Path $editorFolder -Force | Out-Null
@'
using System;
using System.Linq;
using UnityEditor;
using UnityEditor.Build.Reporting;

public static class PipaVerseTesteWebNandeo
{
    public static void Build()
    {
        var scenes = EditorBuildSettings.scenes.Where(scene => scene.enabled).Select(scene => scene.path).ToArray();
        if (scenes.Length == 0) throw new InvalidOperationException("Nenhuma cena habilitada no build.");
        var output = Environment.GetEnvironmentVariable("PIPAVERSE_NANDEO_WEB_OUTPUT");
        if (string.IsNullOrEmpty(output)) throw new InvalidOperationException("Pasta de saida ausente.");
        PlayerSettings.WebGL.compressionFormat = WebGLCompressionFormat.Disabled;
        var report = BuildPipeline.BuildPlayer(scenes, output, BuildTarget.WebGL, BuildOptions.None);
        if (report.summary.result != BuildResult.Succeeded)
            throw new InvalidOperationException("Falha no build Unity Web: " + report.summary.result);
    }
}
'@ | Set-Content -LiteralPath (Join-Path $editorFolder 'PipaVerseTesteWebNandeo.cs') -Encoding UTF8

$env:PIPAVERSE_NANDEO_WEB_OUTPUT = $output
$unityArgs = '-batchmode -quit -buildTarget WebGL -projectPath "{0}" -executeMethod PipaVerseTesteWebNandeo.Build -logFile "{1}"' -f $project, $log
Write-Host "Compilando. Log: $log"
$process = Start-Process -FilePath $Unity -ArgumentList $unityArgs -Wait -PassThru
if ($process.ExitCode -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $output 'index.html'))) {
    if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 55 }
    throw "O Unity nao terminou o build Web. Log completo: $log"
}
Write-Host "Build Web: $output"
if ($Servir) {
    $interfaces = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.IPv4Address }
    foreach ($interface in $interfaces) {
        foreach ($ip in $interface.IPv4Address.IPAddress) { Write-Host "Celular no mesmo Wi-Fi: http://${ip}:8000/" }
    }
    & py -3 -m http.server 8000 --bind 0.0.0.0 --directory $output
}
