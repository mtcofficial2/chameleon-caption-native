# Builds the RELEASE arm64 APK, installs it on the connected phone and drives an end-to-end QA pass
# over adb (Home, Text card typing, Style, Export, Photo graphic picker, Video picker, Designs).
$ErrorActionPreference = 'Continue'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
$adb = Join-Path $sdk 'platform-tools\adb.exe'
$pkg = 'com.chameleon.chameleon_studio'
$shots = Join-Path $Root 'qa-shots'
New-Item -ItemType Directory -Force $shots | Out-Null
Get-ChildItem $shots -Filter *.png | Remove-Item -Force
& $adb start-server 2>&1 | Out-Null
$lines = @(& $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '\tdevice$' })
if ($lines.Count -eq 0) { & $adb devices -l; 'RESULT=NO_DEVICE'; exit 2 }
"PHONE=$((& $adb shell getprop ro.product.model).Trim()) API $((& $adb shell getprop ro.build.version.sdk).Trim())"

function Shot($name) { & $adb shell screencap -p /sdcard/cc_qa.png; & $adb pull /sdcard/cc_qa.png (Join-Path $shots "$name.png") 2>&1 | Out-Null; "SHOT $name" }
function Ui { & $adb shell uiautomator dump /sdcard/cc_ui.xml 2>&1 | Out-Null; [xml]((& $adb exec-out cat /sdcard/cc_ui.xml) -join '') }
function Tap($pattern) {
  $x = Ui
  $n = $x.SelectNodes('//node') | Where-Object { ($_.text -match $pattern) -or ($_.'content-desc' -match $pattern) } | Select-Object -First 1
  if (-not $n) { "TAP_MISS $pattern"; return }
  if ($n.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') {
    $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2); $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
    & $adb shell input tap $cx $cy; "TAP $pattern @ $cx,$cy"
  }
}
function Labels { $x = Ui; ($x.SelectNodes('//node') | ForEach-Object { if ($_.'content-desc') { $_.'content-desc' } elseif ($_.text) { $_.text } } | Where-Object { $_ } | Select-Object -First 40) -join ' | ' }


$pkg = 'com.chameleon.chameleon_studio'
function Fg { (& $adb shell dumpsys window | Select-String 'mCurrentFocus' | Select-Object -First 1).Line }
function Guard { $f = Fg; if ($f -notmatch $pkg -and $f -notmatch 'photopicker|PhotoPicker|documentsui|providers.media') { "ABORT foreground is not the app: $f"; Shot 'zz-abort'; Report; exit 9 } }
function At($x, $y, $why) { Guard; & $adb shell input tap $x $y; "TAP $why @ $x,$y" }
function Report {
  "PID_END=$(& $adb shell pidof $pkg)"
  & $adb shell ls -l /sdcard/Pictures/Chameleon 2>&1 | ForEach-Object { "$_" }
  & $adb shell rm -f /sdcard/Pictures/ChameleonQA/qa-photo.jpg
  $log = & $adb logcat -d -v brief 2>&1
  $log | Select-String -Pattern 'CC_PREVIEW' | Select-Object -Last 8 | ForEach-Object { $_.Line }
  $vals = @($log | Select-String -Pattern 'edit->frame=([\d\.]+)ms' | ForEach-Object { [double]$_.Matches[0].Groups[1].Value })
  $rend = @($log | Select-String -Pattern 'render=([\d\.]+)ms' | ForEach-Object { [double]$_.Matches[0].Groups[1].Value })
  if ($vals.Count) { $q = $vals | Sort-Object; "PREVIEW_N=$($vals.Count) EDIT_TO_FRAME_MEDIAN=$($q[[int]($q.Count/2)]) P90=$($q[[int]($q.Count*0.9)]) MAX=$($q[-1])" }
  if ($rend.Count) { $r = $rend | Sort-Object; "RENDER_MEDIAN=$($r[[int]($r.Count/2)]) P90=$($r[[int]($r.Count*0.9)]) MAX=$($r[-1])" }
  $log | Select-String -Pattern 'CC_EXPORT|fonts loaded|store unavailable|Could not open|Export failed' | ForEach-Object { $_.Line }
  $log | Select-String -Pattern 'FATAL|E/flutter|Unhandled Exception|SIGSEGV|E/AndroidRuntime' | Select-Object -Last 20 | ForEach-Object { $_.Line }
  "ERROR_LINES=$(@($log | Select-String -Pattern 'FATAL EXCEPTION|E/flutter|SIGSEGV|Unhandled Exception').Count)"
}
& $adb shell wm size
& $adb shell mkdir -p /sdcard/Pictures/ChameleonQA
& $adb push (Join-Path $PSScriptRoot 'qa\qa-photo.jpg') /sdcard/Pictures/ChameleonQA/qa-photo.jpg 2>&1 | Out-Null
& $adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Pictures/ChameleonQA/qa-photo.jpg 2>&1 | Out-Null
& $adb shell am force-stop $pkg
& $adb logcat -c
& $adb shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>&1 | Out-Null
Start-Sleep -Seconds 5
Shot 'v2-01-home'
At 539 875 'Text card'; Start-Sleep -Seconds 2
At 539 1593 'Headline field'; Start-Sleep -Milliseconds 900
Guard; & $adb shell input text 'Kampala%sfloods%sease%sas%srains%sstop'; Start-Sleep -Seconds 2
Shot 'v2-02-typing'
Guard; & $adb shell input keyevent 4; Start-Sleep -Seconds 1
Guard; Shot 'v2-03-typed'
At 347 1441 'Style tab'; Start-Sleep -Seconds 1
Shot 'v2-04-style'
$x = Ui; $n = $x.SelectNodes('//node') | Where-Object { $_.'content-desc' -match '^Playfair' -or $_.text -match '^Playfair' } | Select-Object -First 1
if ($n -and $n.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') { At ([int](([int]$matches[1]+[int]$matches[3])/2)) ([int](([int]$matches[2]+[int]$matches[4])/2)) 'Playfair'; Start-Sleep -Seconds 1 } else { 'MISS Playfair' }
Shot 'v2-05-font'
At 930 150 'Export'; Start-Sleep -Seconds 3
Shot 'v2-06-export'
At 134 2238 'Home'; Start-Sleep -Seconds 1
At 539 387 'Photo graphic'; Start-Sleep -Seconds 4
Guard; Shot 'v2-07-picker'
"PICKER_FG=$(Fg)"
$x = Ui
$cands = @($x.SelectNodes('//node') | Where-Object { $_.'content-desc' -match '(Photo|Image|photo|image).*(taken|,|20\d\d)' })
"PICKER_ITEMS=$($cands.Count) FIRST=$($cands[0].'content-desc')"
if ($cands.Count -and $cands[0].bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') { At ([int](([int]$matches[1]+[int]$matches[3])/2)) ([int](([int]$matches[2]+[int]$matches[4])/2)) 'first photo'; Start-Sleep -Seconds 2
  $x = Ui; $add = $x.SelectNodes('//node') | Where-Object { $_.text -match '^(Add|Done|Select)' } | Select-Object -First 1
  if ($add -and $add.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') { At ([int](([int]$matches[1]+[int]$matches[3])/2)) ([int](([int]$matches[2]+[int]$matches[4])/2)) 'picker confirm' }
} else { Guard; & $adb shell input keyevent 4; 'PICKER_CANCELLED (no item found)' }
Start-Sleep -Seconds 4
Guard; Shot 'v2-08-photo'
At 539 1593 'Headline field'; Start-Sleep -Milliseconds 900
Guard; & $adb shell input text 'Market%sday%sin%sKampala'; Start-Sleep -Seconds 1
Guard; & $adb shell input keyevent 4; Start-Sleep -Seconds 1
Guard; & $adb shell input swipe 539 900 539 1150 500; Start-Sleep -Seconds 1
Shot 'v2-09-photo-typed'
At 930 150 'Export'; Start-Sleep -Seconds 4
Shot 'v2-10-photo-export'
At 134 2238 'Home'; Start-Sleep -Seconds 1
At 539 628 'Video post'; Start-Sleep -Seconds 4
Guard; Shot 'v2-11-video-picker'
"VIDEO_PICKER_FG=$(Fg)"
& $adb shell input keyevent 4; Start-Sleep -Seconds 2
At 930 150 'Export'; Start-Sleep -Seconds 1
Shot 'v2-12-video-msg'
At 672 2238 'Designs'; Start-Sleep -Seconds 2
Shot 'v2-13-designs'
Report
'RESULT=DONE'
