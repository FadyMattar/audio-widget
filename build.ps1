# build.ps1 - builds the widget exe from the C# code inside AudioWidget.ps1.
# Uses the C# compiler that ships with Windows (.NET Framework 4), so nothing to install.
# Run it again whenever AudioWidget.ps1 changes. Close the widget first.

# ---- settings ----
$AppName       = 'Audio Widget'  # exe name (no .exe)
$IconFile      = 'icon.ico'      # built into the exe; a local 'icon-local.ico' (not committed) wins if present
$CopyToDesktop = $true           # also put a copy of the exe on your Desktop
# -------------------

$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot

$text = [IO.File]::ReadAllText((Join-Path $dir 'AudioWidget.ps1'))
$m = [regex]::Match($text, "(?s)\`$src = @'\r?\n(.*?)\r?\n'@")
if (-not $m.Success) { throw "Could not find the C# code in AudioWidget.ps1" }

$program = @'

namespace BtAudioForce
{
    static class Program
    {
        [System.STAThread]
        static void Main()
        {
            // Settings live in %APPDATA%\AudioWidget, so the exe works from any folder and under any name.
            string dir = System.IO.Path.Combine(System.Environment.GetFolderPath(System.Environment.SpecialFolder.ApplicationData), "AudioWidget");
            System.IO.Directory.CreateDirectory(dir);
            string cfg = System.IO.Path.Combine(dir, "widget.cfg");
            string old = System.IO.Path.Combine(System.AppDomain.CurrentDomain.BaseDirectory, "widget.cfg");
            try { if (!System.IO.File.Exists(cfg) && System.IO.File.Exists(old)) System.IO.File.Copy(old, cfg); } catch { }
#if HASICON
            try { Widget.AppIcon = System.Drawing.Icon.ExtractAssociatedIcon(System.Windows.Forms.Application.ExecutablePath); } catch { }
#endif
            Widget.Start(cfg);
        }
    }
}
'@

# Move this PC's existing widget settings to AppData (first build only).
$appData = Join-Path $env:APPDATA 'AudioWidget'
New-Item -ItemType Directory -Force -Path $appData | Out-Null
$oldCfg = Join-Path $dir 'widget.cfg'
$newCfg = Join-Path $appData 'widget.cfg'
if ((Test-Path $oldCfg) -and -not (Test-Path $newCfg)) { Copy-Item $oldCfg $newCfg; Write-Host "Settings copied to $newCfg" }

$cs = Join-Path $env:TEMP 'AudioWidget.cs'
[IO.File]::WriteAllText($cs, $m.Groups[1].Value + $program)

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw "C# compiler not found: $csc" }

$exe = Join-Path $dir ($AppName + '.exe')
$opts = @('/nologo', '/target:winexe', '/optimize+', '/platform:anycpu', "/out:$exe", '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll')
$ico = Join-Path $dir 'icon-local.ico'
if (-not (Test-Path $ico)) { $ico = Join-Path $dir $IconFile }
if (Test-Path $ico) { $opts += "/win32icon:$ico"; $opts += '/define:HASICON'; Write-Host "Using icon $ico" }

& $csc @opts $cs
if ($LASTEXITCODE -ne 0) { throw "Build failed (is the widget still open?)" }
Remove-Item $cs -ErrorAction SilentlyContinue
Write-Host "Built $exe"

if ($CopyToDesktop) {
    $desk = Join-Path ([Environment]::GetFolderPath('Desktop')) ($AppName + '.exe')
    Copy-Item $exe $desk -Force
    Write-Host "Copied to $desk"
}
