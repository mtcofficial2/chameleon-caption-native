# One-shot local verification on Windows (MSVC Build Tools + Android SDK CMake/Ninja + Flutter).
$ErrorActionPreference = "Continue"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$sdkCmake = Get-ChildItem (Join-Path $env:LOCALAPPDATA "Android\Sdk\cmake") -Directory | Sort-Object Name -Descending | Select-Object -First 1
$env:PATH = (Join-Path $sdkCmake.FullName "bin") + ";C:\src\flutter\bin;" + $env:PATH
$vswhere = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -property installationPath
$vcvars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
$build = Join-Path $Root "build-win"
cmd /c "call ""$vcvars"" >nul && cmake -S ""$Root"" -B ""$build"" -G Ninja -DCMAKE_BUILD_TYPE=Release && cmake --build ""$build"" && ctest --test-dir ""$build"" --output-on-failure"
"CPP_EXIT=$LASTEXITCODE"
Push-Location (Join-Path $Root "app")
flutter pub get
flutter analyze
"ANALYZE_EXIT=$LASTEXITCODE"
$env:CHAMELEON_CORE_LIB = Join-Path $build "core\chameleon_core.dll"
flutter test
"FLUTTER_TEST_EXIT=$LASTEXITCODE"
Pop-Location
