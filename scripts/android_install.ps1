# Builds the debug APK for the connected phone's ABI, installs it, launches it and captures logcat.
$ErrorActionPreference = 'Continue'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
$adb = Join-Path $sdk 'platform-tools\adb.exe'
$pkg = 'com.chameleon.chameleon_studio'
'== adb devices -l'
& $adb start-server 2>&1 | Out-Null
& $adb devices -l
$lines = @(& $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '\S' })
if ($lines.Count -eq 0) { 'RESULT=NO_DEVICE'; exit 2 }
if ($lines -match 'unauthorized') { 'RESULT=UNAUTHORIZED'; exit 3 }
if (-not ($lines -match '\tdevice$')) { "RESULT=DEVICE_STATE $lines"; exit 4 }
$model = (& $adb shell getprop ro.product.model).Trim()
$maker = (& $adb shell getprop ro.product.manufacturer).Trim()
$rel = (& $adb shell getprop ro.build.version.release).Trim()
$api = (& $adb shell getprop ro.build.version.sdk).Trim()
$abi = (& $adb shell getprop ro.product.cpu.abi).Trim()
"PHONE=$maker $model | Android $rel (API $api) | ABI $abi"
$tp = switch ($abi) { 'arm64-v8a' { 'android-arm64' } 'armeabi-v7a' { 'android-arm' } 'x86_64' { 'android-x64' } default { 'android-arm64' } }
$env:PATH = 'C:\src\flutter\bin;' + $env:PATH
Push-Location (Join-Path $Root 'app')
'== flutter pub get'
flutter pub get 2>&1 | Select-Object -Last 3
"== flutter build apk --debug --target-platform $tp"
flutter build apk --debug --target-platform $tp 2>&1
"BUILD_EXIT=$LASTEXITCODE"
Pop-Location
$apk = Join-Path $Root 'app\build\app\outputs\flutter-apk\app-debug.apk'
if (-not (Test-Path $apk)) { 'RESULT=BUILD_FAILED'; exit 5 }
"APK=$apk SIZE_MB=$([math]::Round((Get-Item $apk).Length/1MB,1))"
'== native libs in APK'
tar -tf $apk | Select-String 'lib/.*\.so'
'== adb install'
& $adb install -r $apk 2>&1
"INSTALL_EXIT=$LASTEXITCODE"
& $adb logcat -c
'== launch'
& $adb shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>&1 | Select-Object -Last 2
Start-Sleep -Seconds 8
"PID=$(& $adb shell pidof $pkg)"
'== logcat'
& $adb logcat -d -v brief 2>&1 | Select-String -Pattern 'chameleon|AndroidRuntime|FATAL|flutter|UnsatisfiedLink|dlopen|Invalid argument' | Select-Object -Last 60 | ForEach-Object { $_.Line }
'RESULT=DONE'
