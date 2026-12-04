param([Parameter(Mandatory=$true)][string]$RunDirectory, [switch]$ValidateOnly, [switch]$Restore)
$ErrorActionPreference='Stop'
$data=Join-Path $RunDirectory 'app0\data'
$work=Join-Path (Split-Path $RunDirectory -Parent) 'VR-HUD'
$original=Join-Path $work 'original-data'
$active=Get-Item -LiteralPath $data
if($active.LinkType -notin 'Junction','SymbolicLink'){throw "Expected an AstroHybrid data link at $data"}
$saved=Get-Item -LiteralPath $original -ErrorAction SilentlyContinue
if($saved -and ([IO.Path]::GetDirectoryName([string]@($active.Target)[0]) -ne $work)){throw 'The VR HUD backup belongs to a different active layout.'}
if($Restore){
    if(!$saved){return}
    $detached=Join-Path $work ('detached-'+[Guid]::NewGuid())
    [IO.Directory]::Move($data,$detached)
    try{[IO.Directory]::Move($original,$data)}catch{[IO.Directory]::Move($detached,$data);throw}
    [IO.Directory]::Delete($detached)
    return
}
$source=[string]@($active.Target)[0]
if($saved){$source=[string]@($saved.Target)[0]}
$encoding=[Text.Encoding]::GetEncoding(28591)
$layouts=@{}
function Replace-LayoutText($text,$before,$after){
    $index=$text.IndexOf($before,[StringComparison]::Ordinal)
    if($index -lt 0 -or $text.LastIndexOf($before,[StringComparison]::Ordinal) -ne $index){
        throw "Unexpected HUD asset content near $before"
    }
    return $text.Remove($index,$before.Length).Insert($index,$after)
}
function Move-Anchor($text,$name,$before,$after,[switch]$AllowChild,[switch]$AllowInheritedScene){
    $token="<Name>$name</Name>"
    $start=$text.IndexOf($token,[StringComparison]::Ordinal)
    if($start -lt 0 -or $text.LastIndexOf($token,[StringComparison]::Ordinal) -ne $start){throw "Missing HUD anchor $name"}
    $end=$text.IndexOf('</LevelObject>',$start,[StringComparison]::Ordinal)
    $block=$text.Substring($start,$end-$start)
    if((!$AllowChild -and $block.Contains('<Parent>')) -or $block.Contains('<Scene type="Enum">0</Scene>') -or (!$AllowInheritedScene -and !$block.Contains('<Scene type="Enum">1</Scene>'))){throw "Unexpected HUD parent or scene for $name"}
    $field='<Position type="Vector3">{0}</Position>'
    return $text.Substring(0,$start)+(Replace-LayoutText $block ($field -f $before) ($field -f $after))+$text.Substring($end)
}
function Set-LayoutContent($relPath,[scriptblock]$transform){
    $script:layouts[$relPath]=& $transform ($encoding.GetString([IO.File]::ReadAllBytes((Join-Path $source $relPath))))
}
foreach($file in 'prompt','holoboard','construction'){
    Set-LayoutContent "prein\save_data\$file.xml" {
        param($text)
        Replace-LayoutText $text '<SafeFrameSize>+90.000 +90.000 +0.000</SafeFrameSize>' '<SafeFrameSize>660.000 370.000 +0.000</SafeFrameSize>'
    }
}
Set-LayoutContent 'prein\save_data\bot_counter.xml' {
    param($text)
    Replace-LayoutText $text '<Pos>+15.900 +7.400 +0.000</Pos>' '<Pos>+7.500 +3.700 +0.000</Pos>'
}
Set-LayoutContent 'prein\levels\ui_coin_counter\level.lvx' {
    param($text)
    $text=Move-Anchor $text '|ui_counter_coin' '11.6 9 0' '6.00 4.5 0'
    Move-Anchor $text '|ui_counter_coin_batch' '14.1974 7.8 0' '7.60 4.1 0'
}
Set-LayoutContent 'prein\levels\ui_level_name_banner\level.lvx' {
    param($text)
    Move-Anchor $text '|ui_level_name_banner_ui' '0 5.4 -0.05' '0 2.9 -0.05'
}
Set-LayoutContent 'prein\levels\ui_world_map_level_selection\level.lvx' {
    param($text)
    $text=Move-Anchor $text '|ui_counter_new|base1' '-16.51 -8.64 0' '-7.60 -4.20 0' -AllowChild
    $text=Move-Anchor $text '|ui_counter_new|joint1' '-16.31 -9 0.1' '-7.40 -4.50 0.1' -AllowChild -AllowInheritedScene
    $text=Move-Anchor $text '|ui_navigator2_in_galaxy' '18.6 -9.14 0' '8.0 -4.30 0'
    $text=Move-Anchor $text '|ui_navigator2_in_speedrun' '18.6 -8.1 0' '8.0 -3.80 0'
    Move-Anchor $text '|ui_navigator2_top_layer' '18.6 -8.1 0' '8.0 -3.80 0'
}
Set-LayoutContent 'prein\levels\ui_world_map_galaxy\level.lvx' {
    param($text)
    Move-Anchor $text '|galaxy_info' '0 8.5 0' '0 4.2 0' -AllowInheritedScene
}
foreach($scanLevel in 'ui_world_map_galaxy_scan','ui_world_map_galaxy_scan_dlc1'){
    Set-LayoutContent "prein\levels\$scanLevel\level.lvx" {
        param($text)
        Move-Anchor $text '|galaxy_info1' '0 8.5 0' '0 4.2 0' -AllowInheritedScene
    }
}
Set-LayoutContent 'prein\levels\ui_hub\level.lvx' {
    param($text)
    $text=Move-Anchor $text '|ui_counter_new|base2' '-16.51 -8.64 0' '-7.60 -4.20 0' -AllowChild
    Move-Anchor $text '|ui_counter_new|joint2' '-16.31 -9 0.1' '-7.40 -4.50 0.1' -AllowChild -AllowInheritedScene
}
Set-LayoutContent 'prein\levels\ui_gyro_reset\level.lvx' {
    param($text)
    Move-Anchor $text '|ui_gyro_reset|ui_navigator_gyro' '19.8 -9.45 0' '8.2 -4.40 0' -AllowChild
}
Set-LayoutContent 'prein\levels\ui_camera_reset\level.lvx' {
    param($text)
    Move-Anchor $text '|ui_camera_reset' '0.43 11.1 -0.0' '0.43 4.80 -0.0' -AllowInheritedScene
}
Set-LayoutContent 'prein\levels\ui_bot_rescue\level.lvx' {
    param($text)
    Move-Anchor $text '|bot_rescue_ui2|ui_navigators' '16.87 -7.95 0.0' '7.80 -3.90 0.0' -AllowChild -AllowInheritedScene
}
Set-LayoutContent 'prein\levels\ui_setting\level.lvx' {
    param($text)
    Move-Anchor $text '|ui_navigator2' '17.46 -8.6 0' '7.80 -4.10 0'
}
foreach($pauseLevel in 'ui_pause_hub','ui_pause_simple'){
    Set-LayoutContent "prein\levels\$pauseLevel\level.lvx" {
        param($text)
        $text=Move-Anchor $text '|ui_counter_bot|base1' '-16.51 -8.64 0' '-7.60 -4.20 0' -AllowChild
        $text=Move-Anchor $text '|ui_counter_bot|joint1' '-16.31 -9 0.1' '-7.40 -4.50 0.1' -AllowChild -AllowInheritedScene
        $text=Move-Anchor $text '|ui_counter_coin' '12.2 9 0' '6.3 4.5 0'
        Move-Anchor $text '|ui_navigator2' '17.9 -7.9 0' '7.9 -3.9 0'
    }
}
Set-LayoutContent 'prein\levels\ui_pause_next\level.lvx' {
    param($text)
    $text=Move-Anchor $text '|ui_counter_bot|base1' '-16.51 -8.64 0' '-7.60 -4.20 0' -AllowChild
    $text=Move-Anchor $text '|ui_counter_bot|joint1' '-16.31 -9 0.1' '-7.40 -4.50 0.1' -AllowChild -AllowInheritedScene
    $text=Move-Anchor $text '|ui_counter_coin' '12.2 9 0' '6.3 4.5 0'
    Move-Anchor $text '|ui_navigator2' '18.9 -6.8 0' '8.0 -3.6 0'
}
foreach($unlockLevel in 'ui_gatcha','ui_preinbot_unlock','ui_special_character_unlock'){
    Set-LayoutContent "prein\levels\$unlockLevel\level.lvx" {
        param($text)
        Move-Anchor $text '|navigator' '16.87 -8.2 0' '7.80 -3.95 0' -AllowInheritedScene
    }
}
if($saved){
    $needsUpdate=$false
    foreach($key in $layouts.Keys){
        $activeFile=Join-Path $data $key
        if(!(Test-Path -LiteralPath $activeFile) -or $encoding.GetString([IO.File]::ReadAllBytes($activeFile)) -cne $layouts[$key]){
            $needsUpdate=$true
            break
        }
    }
    if(!$needsUpdate -or $ValidateOnly){return}
}
if($ValidateOnly){return}
$layer=Join-Path $work ('layout-'+[Guid]::NewGuid())
$null=[IO.Directory]::CreateDirectory($layer)
function Build-LayoutFolder([string]$relative){
    $src=if($relative){Join-Path $source $relative}else{$source}
    foreach($entry in Get-ChildItem -LiteralPath $src -Force){
        $key=if($relative){Join-Path $relative $entry.Name}else{$entry.Name}
        $output=Join-Path $layer $key
        if($layouts.ContainsKey($key)){
            [IO.File]::WriteAllBytes($output,$encoding.GetBytes($layouts[$key]))
        }elseif($entry.PSIsContainer){
            if(@($layouts.Keys | Where-Object {$_.StartsWith($key+'\',[StringComparison]::OrdinalIgnoreCase)}).Count){
                $null=[IO.Directory]::CreateDirectory($output)
                Build-LayoutFolder $key
            }else{
                try{$null=New-Item -ItemType Junction -Path $output -Target $entry.FullName}
                catch{$null=New-Item -ItemType SymbolicLink -Path $output -Target $entry.FullName}
            }
        }else{
            try{$null=New-Item -ItemType HardLink -Path $output -Target $entry.FullName}
            catch{[IO.File]::Copy($entry.FullName,$output)}
        }
    }
}
Build-LayoutFolder ''
foreach($key in $layouts.Keys){
    if($encoding.GetString([IO.File]::ReadAllBytes((Join-Path $layer $key))) -cne $layouts[$key]){throw "Failed to stage $key"}
}
$link=$layer+'-link'
$null=New-Item -ItemType Junction -Path $link -Target $layer
function Remove-LayoutFolder([string]$path){
    foreach($entry in [IO.DirectoryInfo]::new($path).EnumerateFileSystemInfos()){
        if($entry.Attributes -band [IO.FileAttributes]::ReparsePoint){
            if($entry -is [IO.DirectoryInfo]){[IO.Directory]::Delete($entry.FullName)}else{[IO.File]::Delete($entry.FullName)}
        }elseif($entry -is [IO.DirectoryInfo]){
            Remove-LayoutFolder $entry.FullName
        }else{
            [IO.File]::Delete($entry.FullName)
        }
    }
    [IO.Directory]::Delete($path)
}
if($saved){
    $oldLayer=[string]@($active.Target)[0]
    $detached=Join-Path $work ('detached-'+[Guid]::NewGuid())
    [IO.Directory]::Move($data,$detached)
    try{[IO.Directory]::Move($link,$data)}catch{[IO.Directory]::Move($detached,$data);throw}
    [IO.Directory]::Delete($detached)
    if($oldLayer -and $oldLayer.StartsWith($work+'\',[StringComparison]::OrdinalIgnoreCase) -and $oldLayer -ne $layer -and (Test-Path -LiteralPath $oldLayer)){
        Remove-LayoutFolder $oldLayer
    }
}else{
    [IO.Directory]::Move($data,$original)
    try{[IO.Directory]::Move($link,$data)}catch{[IO.Directory]::Move($original,$data);throw}
}
