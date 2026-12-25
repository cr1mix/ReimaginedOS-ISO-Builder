[CmdletBinding()]
param([string]$Version = '1.0.2')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$out = Join-Path $root 'release'
$name = "ReimaginedOS-ISO-Builder-$Version"
$dir = Join-Path $out $name
if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
New-Item -ItemType Directory -Force $dir | Out-Null

& dotnet build "$PSScriptRoot\app\ReimaginedOS.IsoBuilder.csproj" -c Release -nologo -v q -p:Version=$Version -o "$out\bin"
if ($LASTEXITCODE -ne 0) { throw 'The app did not build' }

foreach ($file in 'ReimaginedOS ISO Builder.exe', 'ReimaginedOS ISO Builder.exe.config', 'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.Wpf.dll', 'WebView2Loader.dll') { Copy-Item "$out\bin\$file" $dir }
foreach ($folder in 'engine', 'payload', 'licenses', 'sources') { Copy-Item "$PSScriptRoot\$folder" $dir -Recurse }
Copy-Item "$root\LICENSE", "$root\THIRD-PARTY.md" $dir
Copy-Item "$PSScriptRoot\zip-readme.md" "$dir\README.md"

$list = foreach ($folder in 'engine', 'payload', 'licenses') { Get-ChildItem "$dir\$folder" -Recurse -File -Force | ForEach-Object { "$($_.Length)|$($_.FullName.Substring($dir.Length + 1))" } }
[IO.File]::WriteAllLines("$dir\engine\files.txt", [string[]]$list)

$zip = "$dir.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::Open($zip, 'Create')
try {
    foreach ($file in Get-ChildItem $dir -Recurse -File -Force) {
        $entry = $file.FullName.Substring($out.Length + 1).Replace('\', '/')
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $entry, 'Optimal')
    }
}
finally { $archive.Dispose() }
('{0}  {1}' -f (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower(), (Split-Path $zip -Leaf)) + "`n" | Set-Content "$zip.sha256" -Encoding ascii -NoNewline
'{0:N1} MB  {1}' -f ((Get-Item $zip).Length / 1MB), $zip
