# Compiles the GLSL compute shaders in shaders/ to SPIR-V in resources/shaders/.
# The .spv files are embedded into the executable, so run this before `c3c build`
# whenever a shader changes. Needs glslc from the Vulkan SDK.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$src = Join-Path $root 'shaders'
$out = Join-Path $root 'resources\shaders'
New-Item -ItemType Directory -Force $out | Out-Null

$glslc = (Get-Command glslc -ErrorAction SilentlyContinue).Source
if (-not $glslc -and $env:VULKAN_SDK) { $glslc = Join-Path $env:VULKAN_SDK 'Bin\glslc.exe' }
if (-not $glslc -or -not (Test-Path $glslc)) { throw 'glslc not found: install the Vulkan SDK or put glslc on PATH.' }

$jobs = @(
    @{ In = 'conv3x3.comp';    Out = 'conv3x3_f32.spv'; Args = @() },
    @{ In = 'conv3x3.comp';    Out = 'conv3x3_f16.spv'; Args = @('-DACC_F16') },
    @{ In = 'pack.comp';       Out = 'pack.spv';        Args = @() },
    @{ In = 'upsample2x.comp'; Out = 'upsample2x.spv';  Args = @() },
    @{ In = 'unpack.comp';     Out = 'unpack.spv';      Args = @() }
)
Push-Location $src
try {
    foreach ($j in $jobs) {
        $dst = Join-Path $out $j.Out
        & $glslc --target-env=vulkan1.3 -O @($j.Args) $j.In -o $dst
        if ($LASTEXITCODE -ne 0) { throw "glslc failed on $($j.In)" }
        Write-Host "  $($j.In) -> $($j.Out)"
    }
} finally { Pop-Location }
