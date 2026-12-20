param([Parameter(Mandatory)][string]$RiderHome)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$RiderHome = (Resolve-Path $RiderHome).Path
$build = (Get-Content "$RiderHome\build.txt" -Raw).Trim()
if ($build -notlike 'RD-263.*') { throw 'Rider 2026.3 is required' }
$version = (ConvertFrom-StringData (Get-Content gradle.properties -Raw)).PluginVersion + '-263'
$backend = 'src/dotnet/ReSharperPlugin.BSMT'
dotnet build "$backend/ReSharperPlugin.BSMT.Rider.csproj" -c Release "-p:RiderHome=$RiderHome"
if ($LASTEXITCODE) { throw 'Backend compilation failed' }
$cache = "$PSScriptRoot\build\rider-deps"
New-Item -ItemType Directory -Force $cache | Out-Null
function Get-MavenJar($group, $artifact, $version) {
    $name = "$artifact-$version.jar"
    $file = "$cache\$name"
    if (!(Test-Path $file)) {
        $path = $group.Replace('.', '/')
        curl.exe -fsSL --retry 2 "https://repo.maven.apache.org/maven2/$path/$artifact/$version/$name" -o "$file.tmp"
        if ($LASTEXITCODE) { throw "Download failed for $name" }
        Move-Item "$file.tmp" $file
    }
    $file
}
$compiler = @(
    Get-MavenJar org.jetbrains.kotlin kotlin-compiler-embeddable 2.5.0
    Get-MavenJar org.jetbrains.kotlin kotlin-stdlib 2.5.0
    Get-MavenJar org.jetbrains.kotlin kotlin-script-runtime 2.5.0
    Get-MavenJar org.jetbrains.kotlin kotlin-reflect 2.5.0
    Get-MavenJar org.jetbrains.kotlinx kotlinx-coroutines-core-jvm 1.10.2
    Get-MavenJar org.jetbrains annotations 26.0.2
)
$libs = @(
    Get-MavenJar com.fasterxml.jackson.core jackson-annotations 2.18.4
    Get-MavenJar com.fasterxml.jackson.core jackson-core 2.18.4
    Get-MavenJar com.fasterxml.jackson.core jackson-databind 2.18.4
    Get-MavenJar com.fasterxml.jackson.dataformat jackson-dataformat-xml 2.18.4
    Get-MavenJar com.fasterxml.woodstox woodstox-core 7.1.0
    Get-MavenJar org.codehaus.woodstox stax2-api 4.2.2
)
$platform = (Get-ChildItem "$RiderHome\lib" -Recurse -Filter *.jar).FullName
$platformXml = (Get-ChildItem "$RiderHome\plugins\xml-plugin\lib" -Recurse -Filter *.jar).FullName
$cp = ($libs + $platform + $platformXml) -join ';'
$java = "$RiderHome\jbr\bin\java.exe"
[IO.File]::WriteAllText("$PSScriptRoot/build/kotlin.args", '-classpath "' + $cp.Replace('\','/') + '"')
& $java -cp ($compiler -join ';') org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -jvm-target 21 "@build/kotlin.args" -d build/frontend.jar src/rider/main/kotlin
if ($LASTEXITCODE) { throw 'Kotlin compilation failed' }

Add-Type -AssemblyName System.IO.Compression.FileSystem
function Add-ArchiveFile($archive, $file, $name) {
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, (Resolve-Path $file).Path, $name) | Out-Null
}
$descriptor = Get-Content src/rider/main/resources/META-INF/plugin.xml -Raw -Encoding UTF8
$descriptor = $descriptor.Replace('_PLACEHOLDER_', $version).Replace('since-build="2021.2"', 'since-build="263" until-build="263.*"')
[IO.File]::WriteAllText("$PSScriptRoot/build/plugin.xml", $descriptor)
$jar = [IO.Compression.ZipFile]::Open("$PSScriptRoot/build/frontend.jar", 'Update')
try {
    Add-ArchiveFile $jar build/plugin.xml META-INF/plugin.xml
    Add-ArchiveFile $jar dependencies.json META-INF/dependencies.json
} finally { $jar.Dispose() }

$out = "$PSScriptRoot\build\distributions"
New-Item -ItemType Directory -Force $out | Out-Null
$zip = [IO.Compression.ZipFile]::Open("$out\BSMT-$version.tmp", 'Create')
try {
    Add-ArchiveFile $zip build/frontend.jar BSMT/lib/BSMT.jar
    foreach ($lib in $libs) {
        Add-ArchiveFile $zip $lib "BSMT/lib/$([IO.Path]::GetFileName($lib))"
    }
    foreach ($ext in 'dll','pdb') {
        $name = "ReSharperPlugin.BSMT.$ext"
        Add-ArchiveFile $zip "$backend/bin/ReSharperPlugin.BSMT.Rider/Release/$name" "BSMT/dotnet/$name"
    }
    Get-ChildItem projectTemplates -Recurse -File -Force | ForEach-Object {
        $relative = $_.FullName.Substring($PSScriptRoot.Length + 1).Replace('\','/')
        Add-ArchiveFile $zip $_.FullName "BSMT/$relative"
    }
} finally { $zip.Dispose() }
Move-Item "$out\BSMT-$version.tmp" "$out\BSMT-$version.zip" -Force
Write-Output "$out\BSMT-$version.zip"

