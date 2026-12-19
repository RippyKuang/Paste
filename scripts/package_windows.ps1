#Requires -Version 7.0
# Package the CMake install tree. Never include the build tree or a user vault.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$bundle = Join-Path $root 'app\build\windows\x64\runner\Release'
$dist = Join-Path $root 'dist'
$zip = Join-Path $dist 'Paste-windows-x64.zip'
$required = @(
    'LICENSE',
    'paste_app.exe', 'paste_ffi.dll', 'flutter_windows.dll', 'pdfium.dll',
    'pdfrx_pdfium_gate.dll', 'url_launcher_windows_plugin.dll',
    'data/app.so', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin',
    'data/flutter_assets/assets/dictionary/en-zh.bin',
    'data/flutter_assets/assets/dictionary/LICENSE',
    'data/flutter_assets/assets/licenses/typst-assets/LICENSE',
    'data/flutter_assets/assets/licenses/typst-assets/NOTICE'
)

foreach ($name in $required) {
    $file = Get-Item -LiteralPath (Join-Path $bundle $name)
    if ($file.PSIsContainer -or !$file.Length) { throw "Missing or empty file: $name" }
}
$license = Get-FileHash -LiteralPath (Join-Path $root 'LICENSE')
if ((Get-FileHash -LiteralPath (Join-Path $bundle 'LICENSE')).Hash -ne $license.Hash) {
    throw 'The packaged LICENSE differs from the project license.'
}
$rust = Get-FileHash -LiteralPath (Join-Path $root 'rust\target\release\paste_ffi.dll')
if ((Get-FileHash -LiteralPath (Join-Path $bundle 'paste_ffi.dll')).Hash -ne $rust.Hash) {
    throw 'The packaged Rust DLL is stale. Rebuild the Windows app.'
}

$files = Get-ChildItem -LiteralPath $bundle -Force -Recurse
if ($files | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) {
    throw 'Unexpected link in the Windows bundle.'
}
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$temp = Join-Path $dist ([IO.Path]::GetRandomFileName())
try {
    $archive = [IO.Compression.ZipFile]::Open($temp, 'Create')
    try {
        foreach ($file in $files) {
            if ($file.PSIsContainer) { continue }
            $name = [IO.Path]::GetRelativePath($bundle, $file.FullName).Replace('\', '/')
            if ($name -notmatch '^(LICENSE|paste_app\.exe|[^/]+\.dll|data/.+)$') { continue }
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $file.FullName, "Paste/$name"
            ) | Out-Null
        }
    } finally {
        $archive.Dispose()
    }

    $archive = [IO.Compression.ZipFile]::OpenRead($temp)
    try {
        foreach ($name in $required) {
            if (!$archive.GetEntry("Paste/$name").Length) { throw "Missing ZIP entry: $name" }
        }
    } finally {
        $archive.Dispose()
    }
    Move-Item -LiteralPath $temp -Destination $zip -Force
} finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp }
}
Get-FileHash -LiteralPath $zip
