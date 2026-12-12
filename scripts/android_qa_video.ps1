# Release build (arm64-v8a only) + guarded adb QA. Every input checks the foreground app first.
$ErrorActionPreference = 'Continue'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$adb = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
$pkg = 'com.chameleon.chameleon_studio'
$shots = Join-Path $Root 'qa-shots'
New-Item -ItemType Directory -Force $shots | Out-Null
Get-ChildItem $shots -Include *.png,*.mp4 -Recurse | Remove-Item -Force
& $adb start-server 2>&1 | Out-Null
"PHONE=$((& $adb shell getprop ro.product.model).Trim()) SERIAL=$((& $adb get-serialno).Trim())"
# QA only (APK already installed). Wake the screen; never try to unlock a secure lock screen.
& $adb shell input keyevent 224
Start-Sleep -Seconds 1
$kg = (& $adb shell dumpsys window | Select-String 'mDreamingLockscreen=true|isKeyguardShowing=true|mShowingLockscreen=true') -join ' '
"KEYGUARD=$kg FOCUS=$((& $adb shell dumpsys window | Select-String 'mCurrentFocus' | Select-Object -First 1).Line)"
if ($kg) { 'RESULT=PHONE_LOCKED (unlock the S21 and rerun scripts\android_qa_only.ps1)'; exit 7 }
# Cleanup of the previous run's files (screens/dumps now go to /data/local/tmp, which the Gallery never indexes)
& $adb shell rm -f /sdcard/cc_qa.png /sdcard/cc_ui.xml
& $adb shell content delete --uri content://media/external/images/media --where "_display_name='cc_qa.png'" 2>&1 | Out-Null
& $adb shell content delete --uri content://media/external/images/media --where "_display_name='qa-photo.jpg'" 2>&1 | Out-Null
& $adb shell content delete --uri content://media/external/file --where "_display_name='cc_ui.xml'" 2>&1 | Out-Null
"CLEAN_LEFT=$((& $adb shell ls /sdcard/cc_qa.png /sdcard/cc_ui.xml 2>&1) -join ' ')"

function Shot($name) { & $adb shell screencap -p /data/local/tmp/cc_qa.png; & $adb pull /data/local/tmp/cc_qa.png (Join-Path $shots "$name.png") 2>&1 | Out-Null; "SHOT $name" }
function Fg { (& $adb shell dumpsys window | Select-String 'mCurrentFocus' | Select-Object -First 1).Line }
function Ok { $f = Fg; return ($f -match $pkg -or $f -match 'photopicker|documentsui|providers.media') }
function Guard { if (-not (Ok)) { "ABORT foreground: $(Fg)"; Finish; exit 9 } }
function Ui { & $adb shell uiautomator dump /data/local/tmp/cc_ui.xml 2>&1 | Out-Null; try { [xml]((& $adb exec-out cat /data/local/tmp/cc_ui.xml) -join '') } catch { $null } }
function Find($pattern) {
  for ($i = 0; $i -lt 3; $i++) {
    $x = Ui
    if ($x -and ($x.SelectNodes('//node') | Where-Object { $_.package -eq $pkg -or $_.package -match 'photopicker' } | Select-Object -First 1)) {
      $n = $x.SelectNodes('//node') | Where-Object { ($_.text -match $pattern) -or ($_.'content-desc' -match $pattern) -or ($_.hint -match $pattern) } | Select-Object -First 1
      if ($n) { return $n }
    }
    Start-Sleep -Milliseconds 700
  }
  return $null
}
function Tap($pattern) {
  Guard
  $n = Find $pattern
  if (-not $n) { "MISS $pattern"; return $false }
  if ($n.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') {
    $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2); $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
    Guard; & $adb shell input tap $cx $cy; "TAP $pattern @ $cx,$cy"; return $true
  }
  return $false
}
function TapClass($cls) {
  Guard; $x = Ui; if (-not $x) { "MISS $cls"; return }
  $n = $x.SelectNodes('//node') | Where-Object { $_.class -eq $cls -and $_.package -eq $pkg } | Select-Object -First 1
  if ($n -and $n.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') { Guard; & $adb shell input tap ([int](([int]$matches[1]+[int]$matches[3])/2)) ([int](([int]$matches[2]+[int]$matches[4])/2)); "TAP $cls" } else { "MISS $cls" }
}
function Key($k) { Guard; & $adb shell input keyevent $k }
function Finish {
  & $adb shell rm -f /data/local/tmp/cc_qa.png /data/local/tmp/cc_ui.xml /sdcard/Movies/ChameleonQA/qa-clip.mp4 /sdcard/Pictures/ChameleonQA/qa-photo.jpg
  & $adb shell content delete --uri content://media/external/video/media --where "_display_name='qa-clip.mp4'" 2>&1 | Out-Null
  & $adb shell content delete --uri content://media/external/images/media --where "_display_name='qa-photo.jpg'" 2>&1 | Out-Null
  & $adb shell rmdir /sdcard/Movies/ChameleonQA /sdcard/Pictures/ChameleonQA 2>&1 | Out-Null
  "PID_END=$(& $adb shell pidof $pkg)"
  (& $adb shell ls /sdcard/Pictures/Chameleon /sdcard/Download/Chameleon 2>&1) -join ' | '
  $log = & $adb logcat -d -v brief 2>&1
  $vals = @($log | Select-String -Pattern 'edit->frame=([\d\.]+)ms' | ForEach-Object { [double]$_.Matches[0].Groups[1].Value })
  $rend = @($log | Select-String -Pattern 'render=([\d\.]+)ms' | ForEach-Object { [double]$_.Matches[0].Groups[1].Value })
  if ($vals.Count) { $q = $vals | Sort-Object; "PREVIEW_N=$($vals.Count) EDIT_TO_FRAME_MEDIAN=$($q[[int]($q.Count/2)]) P90=$($q[[int]($q.Count*0.9)]) MAX=$($q[-1])" }
  if ($rend.Count) { $r = $rend | Sort-Object; "RENDER_MEDIAN=$($r[[int]($r.Count/2)]) P90=$($r[[int]($r.Count*0.9)])" }
  $log | Select-String -Pattern 'CC_EXPORT|fonts loaded|Could not|Export failed|player error|ChameleonVideo|ChameleonExport' | ForEach-Object { $_.Line }
  $log | Select-String -Pattern 'FATAL|E/flutter|Unhandled Exception|SIGSEGV|E/AndroidRuntime' | Select-Object -Last 15 | ForEach-Object { $_.Line }
  "ERROR_LINES=$(@($log | Select-String -Pattern 'FATAL EXCEPTION|Unhandled Exception|SIGSEGV').Count)"
}


function Descs($pat) { $x = Ui; if ($x) { $x.SelectNodes('//node') | Where-Object { $_.'content-desc' -match $pat } | ForEach-Object { "$($_.'content-desc') $($_.bounds)" } | Select-Object -First 8 } }
function TapNode($n) { if ($n -and $n.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') { Guard; & $adb shell input tap ([int](([int]$matches[1]+[int]$matches[3])/2)) ([int](([int]$matches[2]+[int]$matches[4])/2)); "TAPNODE $($n.'content-desc')"; return $true }; 'TAPNODE miss'; return $false }
& $adb shell mkdir -p /sdcard/Pictures/ChameleonQA /sdcard/Movies/ChameleonQA
& $adb push (Join-Path $PSScriptRoot 'qa\qa-photo.jpg') /sdcard/Pictures/ChameleonQA/qa-photo.jpg 2>&1 | Out-Null
& $adb push (Join-Path $PSScriptRoot 'qa\qa-clip.mp4') /sdcard/Movies/ChameleonQA/qa-clip.mp4 2>&1 | Out-Null
Start-Sleep -Seconds 3
if ((Fg) -match 'photopicker') { & $adb shell input keyevent 4; Start-Sleep -Seconds 1 }
& $adb shell am force-stop $pkg
& $adb logcat -c
& $adb shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>&1 | Out-Null
Start-Sleep -Seconds 6
Guard; Shot 'v00-home'
"FONTS=$((& $adb logcat -d | Select-String 'fonts loaded' | Select-Object -Last 1).Line)"
Tap '^Photo graphic' | Out-String
Start-Sleep -Seconds 4
Guard; "PHOTO_DESCS: $((Descs '^Photo taken') -join ' ; ')"
TapNode (Find '^Photo taken') | Out-String
Start-Sleep -Seconds 2
if ((Fg) -match 'photopicker') { $d = Find '^Done$|^Add$'; if ($d) { TapNode $d | Out-String } }
Start-Sleep -Seconds 4
Guard; Shot 'v01-photo-picked'
"MEDIA_LOG=$((& $adb logcat -d | Select-String 'ChameleonMedia' | ForEach-Object { $_.Line }) -join ' || ')"
Tap '^Export' | Out-String
Start-Sleep -Seconds 4
Shot 'v02-photo-export'
Tap '^Back' | Out-String
Start-Sleep -Seconds 1
Tap '^Video post' | Out-String
Start-Sleep -Seconds 4
Guard; "VIDEO_DESCS: $((Descs '^Video taken') -join ' ; ')"
TapNode (Find '^Video taken.*duration 00:08') | Out-String
Start-Sleep -Seconds 2
if ((Fg) -match 'photopicker') { $d = Find '^Done$|^Add$'; if ($d) { TapNode $d | Out-String } }
Start-Sleep -Seconds 6
Guard; Shot 'v03-video-loaded'
"MEDIA_LOG2=$((& $adb logcat -d | Select-String 'ChameleonMedia|ChameleonVideo' | Select-Object -Last 6 | ForEach-Object { $_.Line }) -join ' || ')"
Tap '^Play$' | Out-String
Start-Sleep -Seconds 2
Shot 'v04-playing-a'
Start-Sleep -Seconds 2
Shot 'v05-playing-b'
"PLAYER_LOG=$((& $adb logcat -d | Select-String 'ChameleonVideo' | Select-Object -Last 8 | ForEach-Object { $_.Line }) -join ' || ')"
Tap '^Pause$' | Out-String
Start-Sleep -Seconds 1
Tap '^Export' | Out-String
Start-Sleep -Seconds 3
Shot 'v06-exporting'
$done = $false
for ($i = 0; $i -lt 75 -and -not $done; $i++) { Start-Sleep -Seconds 2; if (& $adb logcat -d | Select-String 'CC_EXPORT_MP4') { $done = $true } }
Start-Sleep -Seconds 2
Shot 'v07-exported'
"MP4_LOG=$((& $adb logcat -d | Select-String 'CC_EXPORT_MP4|ChameleonExport' | Select-Object -Last 8 | ForEach-Object { $_.Line }) -join ' || ')"
$newest = (& $adb shell 'ls -t /sdcard/Movies/Chameleon/ 2>/dev/null | head -1')
if ($newest) { $newest = "$newest".Trim(); & $adb pull "/sdcard/Movies/Chameleon/$newest" (Join-Path $shots 'export.mp4') 2>&1 | Out-Null; "MP4_PULLED=$newest" } else { 'MP4_PULLED=none' }
Tap '^Back' | Out-String
Finish
'RESULT=DONE'
