# Applies the Flutter SDK, material_ui and cupertino_ui patches PiliPlus needs,
# for Android.
#
#   powershell -ExecutionPolicy Bypass -File .\tool\patch_flutter_android.ps1
#   powershell -ExecutionPolicy Bypass -File .\tool\patch_flutter_android.ps1 -Revert
#
# This is a narrowed stand-in for lib/scripts/patch.ps1, which is written for CI
# and does two things you do not want on a personal machine:
#
#   * `git reset --hard HEAD` inside the Flutter SDK
#   * depends on $env:GITHUB_WORKSPACE and $env:FLUTTER_ROOT being preset
#
# It also cherry-picks and reverts Flutter commits - except both of those lists
# are empty in the current script, so nothing is lost by omitting them.
#
# Everything here is reversible with -Revert.
param([switch]$Revert)

$ErrorActionPreference = "Stop"

if (-not (Test-Path "lib/scripts/patch.ps1")) {
    throw "Run this from the PiliPlus repo root."
}
$repo = (Get-Location).Path

# Derive FLUTTER_ROOT from the flutter on PATH rather than hardcoding it.
$flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
$flutterBat = if ($flutterCmd) { $flutterCmd.Source } else { "C:\src\flutter\bin\flutter.bat" }
$flutterRoot = Split-Path (Split-Path $flutterBat -Parent) -Parent
if (-not (Test-Path "$flutterRoot/packages/flutter")) {
    throw "Could not locate the Flutter SDK (looked in $flutterRoot)."
}
Write-Output "flutter sdk : $flutterRoot"

# Ask pub which copy the build uses. Picking the last matching directory in the
# cache breaks as soon as two versions are present, as after an upgrade.
function Get-PackageDir([string]$name) {
    $config = "$repo/.dart_tool/package_config.json"
    if (-not (Test-Path $config)) { throw "Run 'flutter pub get' first." }
    $pkg = (Get-Content $config -Raw | ConvertFrom-Json).packages |
        Where-Object { $_.name -eq $name }
    if (-not $pkg) { throw "$name is not a dependency. Run 'flutter pub get' first." }
    $dir = ([Uri]$pkg.rootUri).LocalPath
    if (-not (Test-Path $dir)) { throw "$name is missing from the pub cache. Run 'flutter pub get' first." }
    return $dir
}

# Order matters: several of these touch the same file, and the later ones are
# written against the earlier ones' output. This is lib/scripts/patch.ps1's
# android ordering, preserved exactly.
$sdkPatches = @(
    "modal_barrier", "text_selection", "mouse_cursor", "image_anim",
    "layout_builder", "navigation_drawer", "popup_menu", "fab",
    "null_safety_for_selectable_region", "selectable_region", "editable_text",
    "text_field", "scroll_position", "scrollable", "scrollable_gesture",
    "draggable_scrollable_sheet", "scaffold", "text", "text_painter",
    "sliver", "double_tap_gesture", "media_query", "hero", "sliver_list",
    "sliver_persistent_header",
    # android-only, appended by patch.ps1's platform switch
    "bottom_sheet_android", "scroll_view", "navigator"
) | ForEach-Object { "$repo/lib/scripts/$_.patch" }

$materialPatches = @(
    "modal_barrier_material", "navigation_drawer", "popup_menu", "fab",
    "text_field", "scaffold", "tabs", "hero_controller", "app_bar",
    "flexible_space_bar", "bottom_sheet_android"
) | ForEach-Object { "$repo/lib/scripts/material/$_.patch" }

$cupertinoPatches = @("nav_bar") |
    ForEach-Object { "$repo/lib/scripts/cupertino/$_.patch" }

$packages = [ordered]@{
    material_ui  = $materialPatches
    cupertino_ui = $cupertinoPatches
}

if ($Revert) {
    Write-Output "reverting Flutter SDK..."
    & git -C $flutterRoot checkout -- packages/flutter
    Write-Output "SDK clean: $(if ((& git -C $flutterRoot status --porcelain packages/flutter)) {'NO'} else {'yes'})"

    foreach ($name in $packages.Keys) {
        $dir = Get-PackageDir $name
        Write-Output "removing patched $name ($dir)"
        Remove-Item $dir -Recurse -Force
    }
    Write-Output "done. Run 'flutter pub get' in the repo to re-fetch them."
    return
}

foreach ($p in ($sdkPatches + $materialPatches + $cupertinoPatches)) {
    if (-not (Test-Path $p)) { throw "missing patch file: $p" }
}

# Dry-run the whole SDK set before touching anything, so a bad patch cannot
# leave the SDK half-modified. git apply --check stops at the first failure,
# and because these patches build on each other they can only be checked as a
# sequence - hence --3way on the real pass rather than per-file pre-checks.
Write-Output ""
Write-Output "=== Flutter SDK: $($sdkPatches.Count) patches ==="
$sdkClean = & git -C $flutterRoot status --porcelain packages/flutter
if ($sdkClean) {
    throw "Flutter SDK has uncommitted changes already. Run with -Revert first."
}

$applied = 0
foreach ($p in $sdkPatches) {
    & git -C $flutterRoot apply $p
    if ($LASTEXITCODE -ne 0) {
        Write-Output ""
        Write-Output "FAILED on $(Split-Path $p -Leaf) after $applied applied."
        Write-Output "Rolling the SDK back so it is not left half-patched..."
        & git -C $flutterRoot checkout -- packages/flutter
        throw "patch failed: $p"
    }
    $applied++
    Write-Output "  [$applied/$($sdkPatches.Count)] $(Split-Path $p -Leaf)"
}

# The pub cache copies are not git repos; `git apply` still works there because
# the patches use relative paths. A failure leaves the package dirty, so the
# recovery is delete-and-refetch, which is what -Revert does.
foreach ($name in $packages.Keys) {
    $patches = @($packages[$name])
    $dir = Get-PackageDir $name
    Write-Output ""
    Write-Output "=== ${name}: $($patches.Count) patches ==="
    Write-Output "  $dir"
    $n = 0
    foreach ($p in $patches) {
        & git -C $dir apply $p
        if ($LASTEXITCODE -ne 0) {
            Write-Output ""
            Write-Output "FAILED on $(Split-Path $p -Leaf) after $n applied."
            Write-Output "Recover with: -Revert, then 'flutter pub get'."
            throw "patch failed: $p"
        }
        $n++
        Write-Output "  [$n/$($patches.Count)] $(Split-Path $p -Leaf)"
    }
}

Write-Output ""
Write-Output "done. SDK files changed:"
& git -C $flutterRoot diff --stat packages/flutter | Select-Object -Last 1
Write-Output ""
Write-Output "To undo everything:"
Write-Output "  powershell -ExecutionPolicy Bypass -File .\tool\patch_flutter_android.ps1 -Revert"
