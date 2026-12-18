param([switch]$ValidateOnly, [switch]$ApplyOnly, [switch]$PreviewOnly, [switch]$LaunchSilent, [string]$SettingsFile)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (!$SettingsFile) { $SettingsFile = Join-Path $root 'vr-launcher-settings.json' }
$widths = @(1600, 1792, 2048, 2560, 3200, 3520, 4512, 5184, 6000)
$dlssModes = @('Performance','Balanced','Quality','DLAA')

function Get-SelectedGpuInfo([string]$adapterName) {
    $activeVcs = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -and ($_.ConfigManagerErrorCode -eq $null -or $_.ConfigManagerErrorCode -eq 0)
    })
    $activeNames = @($activeVcs | ForEach-Object { [string]$_.Name } | Where-Object { $_ } | Sort-Object -Unique)
    $candidates = @()
    $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    if (Test-Path -LiteralPath $regPath) {
        foreach ($key in (Get-ChildItem -LiteralPath $regPath -ErrorAction SilentlyContinue)) {
            try {
                $props = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
                $desc = [string]$props.DriverDesc
                $mem = $props.'HardwareInformation.qwMemorySize'
                $bytes = 0L
                if ($mem -is [byte[]] -and $mem.Length -ge 8) {
                    $bytes = [BitConverter]::ToInt64($mem, 0)
                } elseif ($mem -is [byte[]] -and $mem.Length -eq 4) {
                    $bytes = [int64][BitConverter]::ToUInt32($mem, 0)
                } elseif ($mem -is [ValueType]) {
                    $bytes = [int64]$mem
                }
                if ($desc -and $bytes -gt 0) {
                    if ($activeNames.Count -eq 0 -or ($activeNames -contains $desc)) {
                        $candidates += [pscustomobject]@{ Name = $desc; Bytes = $bytes }
                    }
                }
            } catch {}
        }
    }
    if ($candidates.Count -eq 0) {
        foreach ($vc in $activeVcs) {
            if ($vc.Name -and $vc.AdapterRAM -is [ValueType] -and [int64]$vc.AdapterRAM -gt 0) {
                $candidates += [pscustomobject]@{ Name = [string]$vc.Name; Bytes = [int64]$vc.AdapterRAM }
            }
        }
    }
    if ($candidates.Count -eq 0) { return [pscustomobject]@{ Name = ''; Bytes = 0L } }
    if ($adapterName -and $adapterName -ne 'Automatic') {
        $exact = @($candidates | Where-Object { $_.Name -ieq $adapterName -or $_.Name -like "*$adapterName*" -or $adapterName -like "*$($_.Name)*" })
        if ($exact.Count -gt 0) {
            return $exact | Sort-Object -Property Bytes -Descending | Select-Object -First 1
        }
        return [pscustomobject]@{ Name = $adapterName; Bytes = 0L }
    }
    $physical = @($candidates | Where-Object { $_.Name -notmatch 'Virtual Desktop|Parsec|Meta Virtual|LuminonCore|Basic Render' })
    $pool = if ($physical.Count -gt 0) { $physical } else { $candidates }
    return $pool | Sort-Object -Property Bytes -Descending | Select-Object -First 1
}
function Get-GpuAdapterVramBytes([string]$adapterName) {
    return [int64](Get-SelectedGpuInfo $adapterName).Bytes
}
function Get-LiveUsedVramMb {
    try {
        $samples = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -ErrorAction Stop).CounterSamples
        $maxBytes = 0L
        foreach ($s in $samples) {
            $val = [int64]$s.CookedValue
            if ($val -gt $maxBytes) { $maxBytes = $val }
        }
        return [int][Math]::Floor($maxBytes / 1MB)
    } catch {
        return 0
    }
}
function Read-Settings {
    $vramBytes = Get-GpuAdapterVramBytes 'Automatic'
    $lowVram = ($vramBytes -gt 0 -and $vramBytes -lt 15032385536)
    $constrained = ($vramBytes -gt 0 -and $vramBytes -lt 21474836480)
    $hasRtx = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'RTX' }).Count -gt 0
    $defaultWidth = if ($lowVram) { if ($hasRtx) { 2048 } else { 1792 } } elseif ($constrained) { if ($hasRtx) { 3200 } else { 2560 } } else { 3520 }
    $defaultDlss = $constrained -and $hasRtx
    $defaultDlssMode = if ($lowVram) { 'Balanced' } else { 'Quality' }
    $settings = [ordered]@{ ResolutionWidth=$defaultWidth; DlssSuperResolution=$defaultDlss; DlssMode=$defaultDlssMode; FrameGeneration=$true; Multiplier=2; FlowQuality='Medium'; FlowResolution=25; Overlay=$false; VerboseLogging=$false; SkipIntro=$false }
    $settings.GpuAdapter='Automatic'
    $settings.TriggerStrength=100
    $settings.RumbleScale=100
    $settings.TiltStrength=100
    $settings.TiltToggle=$false
    $settings.MotionControls=$true
    $settings.DualSenseSpeaker=$true
    $settings.DualSenseSpeakerVolume=100
    $settings.PerformanceShadows=$lowVram
    if (Test-Path -LiteralPath $SettingsFile) {
        $saved = Get-Content -LiteralPath $SettingsFile -Raw | ConvertFrom-Json
        foreach ($key in @($settings.Keys)) {
            if ($saved.PSObject.Properties.Name -contains $key) { $settings[$key] = $saved.$key }
        }
    }
    if ($settings.ResolutionWidth -in @(6656, 7168, 8192)) { $settings.ResolutionWidth = 6000 }
    if ($settings.ResolutionWidth -notin $widths) { throw 'Unsupported resolution preset.' }
    if ($settings.DlssMode -cnotin $dlssModes) { throw 'Unsupported DLSS mode.' }
    if ($settings.Multiplier -notin @(2,3,4)) { throw 'Unsupported frame-generation multiplier.' }
    if ($settings.FlowQuality -notin @('Fast','Medium','Quality')) { throw 'Unsupported flow quality.' }
    if ($settings.FlowResolution -notin @(25,50,75,100)) { throw 'Unsupported flow resolution.' }
    if ($settings.TriggerStrength -lt 0 -or $settings.TriggerStrength -gt 100 -or
        $settings.RumbleScale -lt 0 -or $settings.RumbleScale -gt 200 -or
        $settings.TiltStrength -lt 25 -or $settings.TiltStrength -gt 200 -or
        $settings.DualSenseSpeakerVolume -lt 0 -or $settings.DualSenseSpeakerVolume -gt 100) { throw 'Invalid controller strength.' }
    foreach ($key in @('DlssSuperResolution','FrameGeneration','Overlay','VerboseLogging','SkipIntro','TiltToggle','MotionControls','DualSenseSpeaker','PerformanceShadows')) {
        if ($settings[$key] -isnot [bool]) { throw "Invalid boolean setting: $key" }
    }
    return $settings
}
function Get-ResolutionIssue($width,$sr,$mode) {
    if ($width -eq 6000 -and (!$sr -or $mode -eq 'DLAA')) {
        return "$width pixels per eye exceeds Construction's native graphics pool. Choose DLSS reconstruction or a native width up to 5184."
    }
}
function Assert-Resolution($settings) {
    $issue=Get-ResolutionIssue $settings.ResolutionWidth $settings.DlssSuperResolution $settings.DlssMode
    if ($issue) { throw $issue }
}
function Save-Settings($settings) {
    Assert-Resolution $settings
    $temporary = "$SettingsFile.tmp"
    $settings | ConvertTo-Json | Set-Content -LiteralPath $temporary -Encoding UTF8
    Move-Item -LiteralPath $temporary -Destination $SettingsFile -Force
}
function Set-IniValue($lines, [string]$section, [string]$key, [string]$value) {
    $start = -1; $end = $lines.Count
    for ($i=0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -ieq "[$section]") { $start=$i; break }
    }
    if ($start -ge 0) {
        for ($i=$start+1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim().StartsWith('[')) { $end=$i; break } }
        for ($i=$start+1; $i -lt $end; $i++) {
            if ($lines[$i] -match ('^\s*' + [regex]::Escape($key) + '\s*=')) {
                if ($lines[$i] -ceq "$key=$value") { return $false }
                $lines[$i]="$key=$value"
                return $true
            }
        }
        $lines.Insert($end,"$key=$value")
    } else { $lines.Add("[$section]"); $lines.Add("$key=$value") }
    return $true
}
function Update-IniFile([string]$path, [System.Collections.IDictionary]$sections) {
    $lines = New-Object 'System.Collections.Generic.List[string]'
    if ([IO.File]::Exists($path)) { $lines.AddRange([string[]][IO.File]::ReadAllLines($path)) }
    $changed = $false
    foreach ($section in $sections.Keys) {
        foreach ($key in $sections[$section].Keys) {
            if (Set-IniValue $lines $section $key $sections[$section][$key]) { $changed = $true }
        }
    }
    if (!$changed) { return }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) | Out-Null
    [IO.File]::WriteAllLines($path,$lines)
}
function File-Hash([string]$path) {
    $stream=[IO.File]::OpenRead($path); $sha=[Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') }
    finally { $sha.Dispose(); $stream.Dispose() }
}
function Game-Executable($settings) {
    if ($settings.DlssSuperResolution -and $settings.DlssMode -ne 'DLAA') { return 'AstroBot-NonRT-SoftAssert-DLSS-PhysicsGuard.exe' }
    if ($settings.ResolutionWidth -eq 3200 -and (Test-Path -LiteralPath (Join-Path $root 'Build\RunHybrid\AstroBot-NonRT-SoftAssert-Gameplay4K-PhysicsGuard-3200.exe'))) {
        return 'AstroBot-NonRT-SoftAssert-Gameplay4K-PhysicsGuard-3200.exe'
    }
    return 'AstroBot-NonRT-SoftAssert-Gameplay4K-PhysicsGuard.exe'
}
function Use-ConstructionRenderer($settings) {
    $native5184 = $settings.ResolutionWidth -eq 5184 -and (!$settings.DlssSuperResolution -or $settings.DlssMode -eq 'DLAA')
    $quality6000 = $settings.ResolutionWidth -eq 6000 -and $settings.DlssSuperResolution -and $settings.DlssMode -eq 'Quality'
    return $native5184 -or $quality6000
}
function Ensure-VrInstalled([bool]$Interactive = $false) {
    $run = Join-Path $root 'Build\RunHybrid'
    $baseExe = Join-Path $run 'AstroBot-NonRT-SoftAssert.exe'
    if (!(Test-Path -LiteralPath $baseExe)) {
        $ahExe = Join-Path $root 'AstroHybrid.exe'
        if ($Interactive -and (Test-Path -LiteralPath $ahExe)) {
            $choice = [Windows.Forms.MessageBox]::Show(
                "First-time setup is needed before launching VR.`n`nAstroHybrid will open so you can select your decrypted Astro Bot (PPSA21567 v01.019.000) game dump folder. Once setup completes, close AstroHybrid and VR setup will finish automatically.",
                'AstroHybrid VR First-Time Setup',
                [Windows.Forms.MessageBoxButtons]::OKCancel,
                [Windows.Forms.MessageBoxIcon]::Information
            )
            if ($choice -ne [Windows.Forms.DialogResult]::OK) {
                throw 'First-time setup was cancelled. Run AstroHybrid.exe once to set up your game dump, then reopen the VR launcher.'
            }
            Start-Process -FilePath $ahExe -WorkingDirectory $root -Wait
        }
        if (!(Test-Path -LiteralPath $baseExe)) {
            throw 'Base game executable not found (Build\RunHybrid\AstroBot-NonRT-SoftAssert.exe). Open AstroHybrid.exe and complete setup with your decrypted PPSA21567 v01.019.000 dump first.'
        }
    }
    $installer = Join-Path $root 'Install-VR.ps1'
    if (!(Test-Path -LiteralPath $installer)) { return }
    $pkgPath = Join-Path $root 'vr-package.json'
    $expectedVersion = $null
    if (Test-Path -LiteralPath $pkgPath) {
        try { $expectedVersion = [string](Get-Content -LiteralPath $pkgPath -Raw | ConvertFrom-Json).version } catch {}
    }
    $verPath = Join-Path $run 'AstroHybridVR.version'
    $installedVersion = if (Test-Path -LiteralPath $verPath) { ([IO.File]::ReadAllText($verPath)).Trim() } else { '' }
    $needsInstall = !(Test-Path -LiteralPath (Join-Path $run 'AstroBot-NonRT-SoftAssert-Gameplay4K-PhysicsGuard.exe')) -or
                    !(Test-Path -LiteralPath (Join-Path $run 'AstroBot-NonRT-SoftAssert-DLSS-PhysicsGuard.exe')) -or
                    !(Test-Path -LiteralPath (Join-Path $run 'AstroHybridVR.ready')) -or
                    !(Test-Path -LiteralPath (Join-Path $root 'Build\FrameGeneration\manifests\openxr\openxr-ofxr.json')) -or
                    ($expectedVersion -and $installedVersion -ne $expectedVersion)
    if ($needsInstall) {
        & $installer -InstallDirectory $root | Out-Null
    }
}
function Apply-Settings($settings) {
    Assert-Resolution $settings
    Ensure-VrInstalled $false
    $run = Join-Path $root 'Build\RunHybrid'
    $game = Join-Path $run (Game-Executable $settings)
    if (!(Test-Path -LiteralPath $game)) { throw "Missing game executable: $game`n`nRun Install VR.bat first to create the VR game executables." }
    $running = [Diagnostics.Process]::GetProcesses() | Where-Object { $_.ProcessName -like 'AstroBot*' } | Where-Object { try { $_.MainModule.FileName.StartsWith("$run\",[StringComparison]::OrdinalIgnoreCase) } catch { $true } }
    if ($running) { throw 'Close Astro Bot before starting another session or applying these settings.' }
    $staged = Join-Path $root 'Build\HeadsetProjectionPreview\kyty_gpu.dll'
    $detailedDraws = $settings.VerboseLogging -or
                     ($env:KYTY_STEREO_COMMIT_TIMING -eq '1') -or
                     ($env:KYTY_CP_COMMIT_STATS -and $env:KYTY_CP_COMMIT_STATS -ne '0') -or
                     ($env:KYTY_BUFFER_LOOKUP_STATS -and $env:KYTY_BUFFER_LOOKUP_STATS -ne '0')
    if ($settings.DlssSuperResolution) {
        $staged = Join-Path (Split-Path $staged) 'kyty_gpu.dlss.dll'
        if (!(Test-Path -LiteralPath $staged -PathType Leaf)) { throw 'The stereo DLSS renderer is missing.' }
    } elseif ($detailedDraws) {
        $diagnosticRenderer = Join-Path (Split-Path $staged) 'kyty_gpu.diagnostics.dll'
        if (Test-Path -LiteralPath $diagnosticRenderer -PathType Leaf) { $staged = $diagnosticRenderer }
    }
    if (Use-ConstructionRenderer $settings) {
        $staged = Join-Path (Split-Path $staged) 'kyty_gpu.construction.dlss.dll'
        if (!(Test-Path -LiteralPath $staged -PathType Leaf)) { throw 'The high-resolution Construction renderer is missing.' }
    }
    $installed = Join-Path $run 'kyty_gpu.dll'
    $hash = File-Hash $staged
    if ((File-Hash $installed) -ne $hash) {
        [IO.File]::Copy($staged,$installed,$true)
        if ((File-Hash $installed) -ne $hash) { throw 'The renderer copy could not be verified.' }
    }
    [IO.File]::WriteAllText((Join-Path $run 'AstroHybridVR.ready'),$hash)
    $folder = Join-Path $root 'Build\FrameGeneration'
    if ($settings.FrameGeneration -and !(Test-Path -LiteralPath (Join-Path $folder 'ofxr\XR_APILAYER_XRFrameBridge_diagnostic.dll'))) { throw 'The frame-generation package is missing.' }
    $preset = @{Fast=2;Medium=1;Quality=0}[$settings.FlowQuality]
    $scale = @{25=3;50=2;75=1;100=0}[[int]$settings.FlowResolution]
    foreach ($relative in @('Profiles\ofxr-bridge.ini',("Profiles\Profiles\" + (Game-Executable $settings) + '.ini'))) {
        $path=Join-Path $folder $relative
        Update-IniFile $path ([ordered]@{
            ofxr = [ordered]@{ enabled=1; frame_generation=0; backend=2; motion_vectors=0; ofr_enabled=0; preset=$preset; scale=$scale; frame_multiplier=$settings.Multiplier; overlay_enabled=[int]$settings.Overlay; diagnostics=[int]$settings.VerboseLogging }
            'route.ofxr_new' = [ordered]@{ motion_vectors=0; preset=$preset; scale=$scale; frame_multiplier=$settings.Multiplier }
        })
    }
    $ini=Join-Path $folder 'ofxr\ofxr_bridge.ini'
    Update-IniFile $ini ([ordered]@{
        overlay = @{ position=$(if($settings.Overlay){'elliott_bottom'}else{'off'}) }
        diagnostics = @{ logging_enabled=[int]$settings.VerboseLogging }
    })
    Save-Settings $settings
}
function Use-LargeEyeTargets($width,$sr,$mode) {
    return $width -ge 3520 -or ($width -eq 3200 -and $sr -and $mode -ne 'DLAA')
}
function Start-Game($settings) {
    foreach ($bat in @('Play AstroHybrid VR.bat','Run-AstroHybrid.bat')) {
        if (!(Test-Path -LiteralPath (Join-Path $root $bat))) {
            throw "Required launcher script is missing: $bat. Re-extract the AstroHybrid VR package into this folder."
        }
    }
    Apply-Settings $settings
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=$env:ComSpec
    $start.Arguments='/d /c "Play AstroHybrid VR.bat"'
    $start.WorkingDirectory=$root; $start.UseShellExecute=$false; $start.CreateNoWindow=$true
    $environment=$start.EnvironmentVariables
    # Keep per-draw GPU markers with the existing detailed-diagnostics option.
    if (!$environment.ContainsKey('KYTY_DEVICE_FAULT_DIAGNOSTICS')) {
        $environment['KYTY_DEVICE_FAULT_DIAGNOSTICS'] = if ($settings.VerboseLogging) { 'checkpoints' } else { '0' }
    }
    # A full allocation census walks both driver and emulator data on the rendering thread.
    if (!$environment.ContainsKey('KYTY_VRAM_STATS')) {
        $environment['KYTY_VRAM_STATS'] = [string][int]$settings.VerboseLogging
    }
    $environment['ASTROHYBRID_EXE']=(Game-Executable $settings)
    if ($settings.GpuAdapter -ne 'Automatic') {
        $name=$settings.GpuAdapter
        $token=[regex]::Match($name,'(?:RTX\s*(?:PRO\s*|A)?|GTX\s*)\d{3,4}(?:\s*(?:Ti|SUPER|Ada))?|Arc\s*[AB]?\d{3}|(?:UHD|Iris(?:\s*Xe)?|HD)\s*Graphics(?:\s*\d{3})?|RX\s*\d{4}(?:\s*XT)?','IgnoreCase')
        $environment['ANYPS5_GPU']=if ($token.Success) { $token.Value } else { $name }
    }
    $environment['ASTROHYBRID_TRIGGER_STRENGTH']=[string]$settings.TriggerStrength
    $environment['ASTROHYBRID_RUMBLE_SCALE']=[string]$settings.RumbleScale
    $environment['ASTROHYBRID_TILT_STRENGTH']=[string]$settings.TiltStrength
    $environment['ASTROHYBRID_TILT_TOGGLE']=[string][int]$settings.TiltToggle
    $environment['ASTROHYBRID_PAD_MOTION']=[string][int]$settings.MotionControls
    $environment['ASTROHYBRID_DS_SPEAKER_VOLUME']=[string]$settings.DualSenseSpeakerVolume
    if (!$settings.DualSenseSpeaker) {
        $environment['ASTROHYBRID_DS_SPEAKER']='0'
        $environment['ASTROHYBRID_DS_WIRELESS_SPEAKER']='0'
    }
    $environment['ASTROHYBRID_DLSS']=[string][int]$settings.DlssSuperResolution
    if ($settings.DlssSuperResolution) {
        $environment['ASTROHYBRID_CUDA_HOLE']='1'
        $environment['ASTROHYBRID_DLSS_QUALITY']=$settings.DlssMode.ToLowerInvariant()
    }
    $environment['ASTROHYBRID_VR_HEADSET_PROJECTION']='1'
    $environment['KYTY_VR_EYE_WIDTH']="$($settings.ResolutionWidth)"
    $environment['KYTY_VR_OUTPUT_PIXELS']='6.5'
    $gpuInfo = Get-SelectedGpuInfo $settings.GpuAdapter
    $vramBytes = [int64]$gpuInfo.Bytes
    if (!$environment.ContainsKey('KYTY_SUBMIT_WAIT_BEFORE_SIGNAL')) {
        # Upstream #369: async semaphore wait avoids RTX 50 HAGS freeze; keep sync path on AMD.
        $environment['KYTY_SUBMIT_WAIT_BEFORE_SIGNAL'] = if ($gpuInfo.Name -match '\bAMD\b|Radeon') { '1' } else { '0' }
    }
    $constrainedVram = ($vramBytes -gt 0 -and $vramBytes -lt 21474836480)
    $vramMb = if ($vramBytes -gt 0) { [int][Math]::Floor($vramBytes / 1MB) } else { 0 }
    $staticBudgetMb = if ($constrainedVram) {
        $fgReserveMb = if ($settings.FrameGeneration) { 512 } else { 0 }
        $reserveMb = [Math]::Max(2560, [Math]::Floor($vramMb * 0.25)) + $fgReserveMb
        [int][Math]::Max(6144, $vramMb - $reserveMb)
    } else {
        23552
    }
    $usedVramMb = Get-LiveUsedVramMb
    $effectiveBudgetMb = $staticBudgetMb
    if ($vramMb -gt 0 -and $usedVramMb -gt 0) {
        $freeVramMb = [Math]::Max(0, $vramMb - $usedVramMb)
        $liveHeadroomMb = if ($settings.FrameGeneration) { 2048 } else { 1536 }
        $liveCapMb = [int][Math]::Max(4096, $freeVramMb - $liveHeadroomMb)
        if ($liveCapMb -lt $effectiveBudgetMb) {
            $effectiveBudgetMb = $liveCapMb
        }
    }
    $tightLiveVram = ($effectiveBudgetMb -lt 10240)
    $budgetCapMb = [string]$effectiveBudgetMb
    foreach ($entry in @{
        KYTY_VRAM_BUDGET_MB=$budgetCapMb; KYTY_VRAM_GC_BUDGET='1'
        KYTY_NATIVE_IMAGE_POOL_MB='64'; KYTY_TILER_SCRATCH_POOL_MB='128'; KYTY_BUFFER_LRU_SKIP='1'
        KYTY_RAM_SMALL_UPLOAD_RING='1'; KYTY_GUEST_BACKING_LAZY_COMMIT='1'; KYTY_GUEST_BACKING_LAZY_ZERO='1'
    }.GetEnumerator()) {
        if (!$environment.ContainsKey($entry.Key)) { $environment[$entry.Key]=$entry.Value }
    }
    $environment['ASTROHYBRID_SKIP_INTRO']="$([int]$settings.SkipIntro)"
    if ($settings.PerformanceShadows -and !$environment.ContainsKey('KYTY_VR_SHADOW_CULL_SCALE')) {
        $environment['KYTY_VR_SHADOW_CULL_SCALE']='0.75'
    }
    $large=Use-LargeEyeTargets $settings.ResolutionWidth $settings.DlssSuperResolution $settings.DlssMode
    $environment['ASTROHYBRID_VR_LARGE_TARGETS']=[string][int]$large
    if ($large) {
        $environment['KYTY_GUEST_BACKING_LAZY_COMMIT']='1'
        $environment['KYTY_GUEST_BACKING_LAZY_ZERO']='1'
        $environment['KYTY_NATIVE_IMAGE_POOL_MB']='64'
        $environment['KYTY_TILER_SCRATCH_POOL_MB']='32'
        $environment['KYTY_VRAM_IDLE_FRAMES']='45'
        $environment['KYTY_VRAM_PRESSURE_FRAMES']='16'
        if ($settings.ResolutionWidth -ge 4512) {
            $environment['KYTY_VRAM_IDLE_FRAMES']='30'
            $environment['KYTY_VRAM_PRESSURE_FRAMES']='8'
            $environment['KYTY_VRAM_GC_BUDGET']='1'
            if (!$constrainedVram) { $environment['KYTY_VRAM_BUDGET_MB']='21000' }
            $environment['KYTY_RAM_SMALL_UPLOAD_RING']='1'
            $environment['KYTY_STREAM_RING_HOST']='1'
            $environment['KYTY_TEXTURE_STAGING_REBAR']='0'
            $environment['KYTY_TILER_SCRATCH_POOL_MB']='16'
            $environment['KYTY_NATIVE_IMAGE_POOL_MB']='32'
            if (($settings.ResolutionWidth -eq 6000 -or $settings.FrameGeneration) -and (Use-ConstructionRenderer $settings)) {
                if (!$constrainedVram) { $environment['KYTY_VRAM_BUDGET_MB']='18000' }
                $environment['KYTY_VRAM_IDLE_FRAMES']='16'
                $environment['KYTY_VRAM_PRESSURE_FRAMES']='4'
            }
        }
    }
    if ($constrainedVram -or $tightLiveVram) {
        # 16 GB and smaller GPUs (or cards with heavy background VRAM usage) need host staging/stream
        # rings, real compositor headroom, and steady eviction without thrashing active scene textures.
        $lowVram = ($vramBytes -gt 0 -and $vramBytes -lt 15032385536) -or ($effectiveBudgetMb -lt 9216)
        $environment['KYTY_VRAM_GC_BUDGET']='1'
        $environment['KYTY_VRAM_IDLE_FRAMES']=if ($lowVram) { '60' } else { '120' }
        $environment['KYTY_VRAM_PRESSURE_FRAMES']=if ($lowVram) { '8' } else { '16' }
        $environment['KYTY_VRAM_IDLE_BUFFER_FRAMES']=if ($lowVram) { '120' } else { '240' }
        $environment['KYTY_VRAM_PRESSURE_BUFFER_FRAMES']=if ($lowVram) { '12' } else { '24' }
        $environment['KYTY_NATIVE_IMAGE_POOL_MB']='16'
        $environment['KYTY_NATIVE_IMAGE_POOL_IDLE_MS']='1000'
        $environment['KYTY_TILER_SCRATCH_POOL_MB']='16'
        $environment['KYTY_TILER_SCRATCH_POOL_IDLE_MS']='1000'
        $environment['KYTY_RAM_SMALL_UPLOAD_RING']='1'
        $environment['KYTY_STREAM_RING_HOST']='1'
        $environment['KYTY_TEXTURE_STAGING_REBAR']='0'
    }
    # Isolate the chosen mode from older globally armed OFXR copies.
    $environment['XRFG_DISABLE_OFXR_BRIDGE']='1'
    $environment['OFXR_DISABLE_VULKAN_QUEUE_LAYER']='1'
    $environment['KYTY_VR_FRAME_GENERATION']='off'
    if ($settings.FrameGeneration) {
        $folder=Join-Path $root 'Build\FrameGeneration'
        $environment['XR_API_LAYER_PATH']=Join-Path $folder 'manifests\openxr'
        $environment['VK_ADD_LAYER_PATH']=Join-Path $folder 'manifests\vulkan'
        $environment['VK_INSTANCE_LAYERS']='VK_LAYER_OFXRBridge_queue_serialize'
        $environment['OFXR_BRIDGE_PROFILE_DIR']=Join-Path $folder 'Profiles'
        $environment['KYTY_VR_FRAME_GENERATION']='ofxr'
        if (!$environment['KYTY_VRAM_BUDGET_MB']) { $environment['KYTY_VRAM_BUDGET_MB']=$budgetCapMb }
    } else {
        $environment['XR_ENABLE_API_LAYERS']=''
        $environment['VK_INSTANCE_LAYERS']=''
    }
    [Diagnostics.Process]::Start($start) | Out-Null
}

$settings=Read-Settings
if ($ValidateOnly) { Assert-Resolution $settings; $settings | ConvertTo-Json; exit 0 }
if ($ApplyOnly) { Apply-Settings $settings; 'Settings applied; game was not launched.'; exit 0 }
if ($LaunchSilent) { Start-Game $settings; 'VR launch started.'; exit 0 }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
if (!$PreviewOnly) {
    try {
        Ensure-VrInstalled $true
    } catch {
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, 'AstroHybrid VR Setup', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        exit 1
    }
}
$form=New-Object Windows.Forms.Form
$form.Text='AstroHybrid VR Launcher'; $form.ClientSize=New-Object Drawing.Size(560,560)
$form.StartPosition='CenterScreen'; $form.FormBorderStyle='FixedDialog'; $form.MaximizeBox=$false
$form.Font=New-Object Drawing.Font('Segoe UI',10)
$header=New-Object Windows.Forms.Label
$header.Text='Astro Bot VR'; $header.Font=New-Object Drawing.Font('Segoe UI',18,[Drawing.FontStyle]::Bold)
$header.SetBounds(24,16,500,38); $form.Controls.Add($header)
$intro=New-Object Windows.Forms.Label
$intro.Text='Both eyes render in the same game frame. Settings are saved for next time.'
$intro.SetBounds(25,61,510,45); $form.Controls.Add($intro)
function Add-Choice([string]$label,[int]$y,[object[]]$items,[object]$selected,$parent=$form) {
    $caption=New-Object Windows.Forms.Label; $caption.Text=$label; $caption.SetBounds(25,$y+4,225,26); $parent.Controls.Add($caption)
    $choice=New-Object Windows.Forms.ComboBox; $choice.DropDownStyle='DropDownList'
    $choice.SetBounds(260,$y,270,28); foreach($item in $items){[void]$choice.Items.Add([string]$item)}
    $choice.SelectedItem=[string]$selected; $parent.Controls.Add($choice); return $choice
}
$resolution=Add-Choice 'Per-eye output width' 112 @($widths | ForEach-Object {"$_ pixels"}) "$($settings.ResolutionWidth) pixels"
$hint=New-Object Windows.Forms.Label
$showResolutionHint={
    $width=[int]($resolution.SelectedItem -replace ' pixels','')
    $issue=Get-ResolutionIssue $width $dlss.Checked $dlssMode.SelectedItem
    $vramBytes = Get-GpuAdapterVramBytes $settings.GpuAdapter
    $lowVram = ($vramBytes -gt 0 -and $vramBytes -lt 15032385536)
    $vramWarning = (($vramBytes -gt 0 -and $vramBytes -lt 21474836480) -and (($width -ge 3520 -and (!$dlss.Checked -or $dlssMode.SelectedItem -eq 'DLAA')) -or $width -ge 4512)) -or ($lowVram -and (($width -ge 2560 -and (!$dlss.Checked -or $dlssMode.SelectedItem -eq 'DLAA')) -or $width -ge 3200))
    if ($issue) {
        $hint.ForeColor=[Drawing.Color]::Firebrick
        $hint.Text=$issue
    } elseif ($vramWarning) {
        $vramGiB=[Math]::Round($vramBytes / 1GB, 1)
        $modeLabel = if ($dlss.Checked -and $dlssMode.SelectedItem -ne 'DLAA') { "with DLSS $($dlssMode.SelectedItem)" } else { 'without DLSS scaling' }
        $hint.ForeColor=[Drawing.Color]::DarkOrange
        $hint.Text="$vramGiB GB GPU detected: $width px $modeLabel can exceed VRAM and slow down. Use 2560-3200 px or enable DLSS Quality/Balanced."
    } elseif ($dlss.Checked -and $dlssMode.SelectedItem -ne 'DLAA') {
        $hint.ForeColor=[Drawing.Color]::DimGray
        $hint.Text="DLSS $($dlssMode.SelectedItem) renders a smaller image and reconstructs it to $width pixels per eye."
    } else {
        $hint.ForeColor=[Drawing.Color]::DimGray
        $hint.Text="The scene renders at $width pixels per eye. Height follows your headset's proportions."
    }
    if ($play) { $play.Enabled=(!$issue -and !$PreviewOnly) }
    if ($save) { $save.Enabled=!$issue }
}
$resolution.Add_SelectedIndexChanged($showResolutionHint)
$hint.SetBounds(25,148,510,40); $hint.ForeColor=[Drawing.Color]::DimGray; $form.Controls.Add($hint)
$generation=New-Object Windows.Forms.CheckBox; $generation.Text='Enable NVIDIA optical-flow frame generation'
$generation.SetBounds(25,190,510,28); $generation.Checked=$settings.FrameGeneration; $form.Controls.Add($generation)
$multiplier=Add-Choice 'Generated output multiplier' 228 @('2x','3x','4x') "$($settings.Multiplier)x"
$quality=Add-Choice 'Optical-flow quality' 267 @('Fast','Medium','Quality') $settings.FlowQuality
$flow=Add-Choice 'Flow estimation resolution' 306 @('25%','50%','75%','100%') "$($settings.FlowResolution)%"
$overlay=New-Object Windows.Forms.CheckBox; $overlay.Text='Show performance overlay'; $overlay.Checked=$settings.Overlay
$overlay.SetBounds(25,351,300,27); $form.Controls.Add($overlay)
$logging=New-Object Windows.Forms.CheckBox; $logging.Text='Detailed diagnostics (may reduce performance)'; $logging.Checked=$settings.VerboseLogging
$logging.SetBounds(25,380,500,27); $form.Controls.Add($logging)
$skip=New-Object Windows.Forms.CheckBox; $skip.Text='Skip intro'; $skip.Checked=$settings.SkipIntro
$skip.SetBounds(25,409,170,27); $form.Controls.Add($skip)
$perfShadows=New-Object Windows.Forms.CheckBox; $perfShadows.Text='Performance shadow culling (8-12 GB GPUs)'; $perfShadows.Checked=$settings.PerformanceShadows
$perfShadows.SetBounds(205,409,335,27); $form.Controls.Add($perfShadows)
$updateChoices={ $multiplier.Enabled=$generation.Checked; $quality.Enabled=$generation.Checked; $flow.Enabled=$generation.Checked; $overlay.Enabled=$generation.Checked }
$generation.Add_CheckedChanged($updateChoices); & $updateChoices
$dlss=New-Object Windows.Forms.CheckBox; $dlss.Text='DLSS Super Resolution (RTX, experimental)'; $dlss.Checked=$settings.DlssSuperResolution
$dlss.SetBounds(25,437,490,26); $form.Controls.Add($dlss)
$dlssMode=Add-Choice 'DLSS mode' 469 $dlssModes $settings.DlssMode
$dlssMode.Enabled=$dlss.Checked
$dlss.Add_CheckedChanged({ $dlssMode.Enabled=$dlss.Checked })
$dlss.Add_CheckedChanged($showResolutionHint)
$dlssMode.Add_SelectedIndexChanged($showResolutionHint)
$generation.Add_CheckedChanged($showResolutionHint)
function Get-Selections {
    return [ordered]@{DlssSuperResolution=$dlss.Checked; DlssMode=[string]$dlssMode.SelectedItem; ResolutionWidth=[int]($resolution.SelectedItem -replace ' pixels',''); FrameGeneration=$generation.Checked; Multiplier=[int]($multiplier.SelectedItem -replace 'x',''); FlowQuality=[string]$quality.SelectedItem; FlowResolution=[int]($flow.SelectedItem -replace '%',''); Overlay=$overlay.Checked; VerboseLogging=$logging.Checked; SkipIntro=$skip.Checked; PerformanceShadows=$perfShadows.Checked; GpuAdapter=$settings.GpuAdapter; TriggerStrength=$settings.TriggerStrength; RumbleScale=$settings.RumbleScale; TiltStrength=$settings.TiltStrength; TiltToggle=$settings.TiltToggle; MotionControls=$settings.MotionControls; DualSenseSpeaker=$settings.DualSenseSpeaker; DualSenseSpeakerVolume=$settings.DualSenseSpeakerVolume}
}
$devices=New-Object Windows.Forms.Button; $devices.Text='GPU / Controller'; $devices.SetBounds(25,510,154,33); $form.Controls.Add($devices)
$devices.Add_Click({
    $dialog=New-Object Windows.Forms.Form
    $dialog.Text='GPU and controller'; $dialog.ClientSize=New-Object Drawing.Size(560,395)
    $dialog.StartPosition='CenterParent'; $dialog.FormBorderStyle='FixedDialog'
    $dialog.MinimizeBox=$false; $dialog.MaximizeBox=$false
    $dialog.Font=$form.Font

    $adapters=@('Automatic') + @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object -Unique)
    if ($settings.GpuAdapter -notin $adapters) { $adapters+=$settings.GpuAdapter }
    $gpu=Add-Choice 'Graphics adapter' 16 $adapters $settings.GpuAdapter $dialog
    $trigger=Add-Choice 'Adaptive trigger strength (%)' 58 (@(0,25,50,100,$settings.TriggerStrength) | Sort-Object -Unique) $settings.TriggerStrength $dialog
    $rumble=Add-Choice 'Rumble strength (%)' 100 (@(0,25,50,75,100,125,150,175,200,$settings.RumbleScale) | Sort-Object -Unique) $settings.RumbleScale $dialog
    $tilt=Add-Choice 'Right-stick tilt strength (%)' 142 (@(25,50,75,100,125,150,175,200,$settings.TiltStrength) | Sort-Object -Unique) $settings.TiltStrength $dialog
    $speakerVol=Add-Choice 'DualSense speaker volume (%)' 184 (@(0,10,20,30,40,50,60,70,80,90,100,$settings.DualSenseSpeakerVolume) | Sort-Object -Unique) $settings.DualSenseSpeakerVolume $dialog
    $toggle=New-Object Windows.Forms.CheckBox; $toggle.Text='Toggle right-stick tilt'; $toggle.Checked=$settings.TiltToggle; $toggle.SetBounds(25,232,225,30); $dialog.Controls.Add($toggle)
    $motion=New-Object Windows.Forms.CheckBox; $motion.Text='Motion controls (gyro/accel)'; $motion.Checked=$settings.MotionControls; $motion.SetBounds(260,232,270,30); $dialog.Controls.Add($motion)
    $speaker=New-Object Windows.Forms.CheckBox; $speaker.Text='DualSense speaker'; $speaker.Checked=$settings.DualSenseSpeaker; $speaker.SetBounds(25,268,225,30); $dialog.Controls.Add($speaker)
    $speakerVol.Enabled=$speaker.Checked
    $speaker.Add_CheckedChanged({ $speakerVol.Enabled=$speaker.Checked })
    $ok=New-Object Windows.Forms.Button; $ok.Text='OK'; $ok.DialogResult='OK'; $ok.SetBounds(420,336,110,33); $dialog.Controls.Add($ok); $dialog.AcceptButton=$ok
    if ($dialog.ShowDialog($devices.FindForm()) -eq 'OK') {
        $settings.GpuAdapter=[string]$gpu.SelectedItem; $settings.TriggerStrength=[int]$trigger.SelectedItem
        $settings.RumbleScale=[int]$rumble.SelectedItem; $settings.TiltStrength=[int]$tilt.SelectedItem
        $settings.TiltToggle=$toggle.Checked; $settings.MotionControls=$motion.Checked
        $settings.DualSenseSpeaker=$speaker.Checked; $settings.DualSenseSpeakerVolume=[int]$speakerVol.SelectedItem
    }
    $dialog.Dispose()
})
$save=New-Object Windows.Forms.Button; $save.Text='Save'; $save.SetBounds(193,510,100,33); $form.Controls.Add($save)
$save.Add_Click({try {Save-Settings (Get-Selections); $save.Text='Saved'} catch {[Windows.Forms.MessageBox]::Show($_.Exception.Message,'Settings') | Out-Null}})
$cancel=New-Object Windows.Forms.Button; $cancel.Text='Close'; $cancel.SetBounds(306,510,100,33); $form.Controls.Add($cancel); $cancel.Add_Click({$form.Close()})
$play=New-Object Windows.Forms.Button; $play.Text='Start VR'; $play.SetBounds(419,510,110,33); $form.Controls.Add($play)
$play.Add_Click({try {Start-Game (Get-Selections); $form.Close()} catch {[Windows.Forms.MessageBox]::Show($_.Exception.Message,'Unable to start VR') | Out-Null}})
& $showResolutionHint
$form.AcceptButton=$play; $form.CancelButton=$cancel
if ($PreviewOnly) { $play.Enabled=$false; $form.AcceptButton=$null }
[void]$form.ShowDialog()
$form.Dispose()
