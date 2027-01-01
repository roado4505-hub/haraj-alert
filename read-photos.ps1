# Reads the text in an ad's photos (Intel/AMD stickers, "About" screens) with the OCR built into Windows.
# Needs Windows PowerShell 5.1. Prints JSON: a list of { kind, text }. "blue" = a solid blue square, like the
# modern Intel sticker; "photo" and "piece" = the whole photo and enlarged parts of it.
# It only opens photos on haraj.com.sa, and the text it finds is only ever searched for processor names.
param([string]$Urls, [string]$Folder, [int]$Seconds = 40)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$clock = [Diagnostics.Stopwatch]::StartNew()
Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing
[void][Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
[void][Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
[void][Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
[void][Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
[void][Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Wait-Result($Operation, $Type) {
    $task = $asTask.MakeGenericMethod($Type).Invoke($null, @($Operation))
    if (-not $task.Wait(15000)) { throw 'Reading a photo took too long.' }
    $task.Result
}
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US'))
if (-not $engine) { throw 'English text reading is not installed on this computer.' }

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System; using System.Collections.Generic; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class Blue {
  // Boxes around solid, strongly blue, roughly square spots.
  public static List<Rectangle> Find(Bitmap b) {
    int w = b.Width, h = b.Height; var found = new List<Rectangle>();
    var d = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
    var p = new byte[d.Stride * h]; Marshal.Copy(d.Scan0, p, 0, p.Length); b.UnlockBits(d);
    var m = new bool[w * h];
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
      int i = y * d.Stride + x * 3; int B = p[i], G = p[i + 1], R = p[i + 2];
      m[y * w + x] = B > 75 && B - R > 50 && B - G > 18 && R < B * 0.62; }
    var stack = new Stack<int>();
    for (int s = 0; s < m.Length; s++) { if (!m[s]) continue;
      int x0 = w, x1 = 0, y0 = h, y1 = 0, n = 0; stack.Push(s); m[s] = false;
      while (stack.Count > 0) { int c = stack.Pop(); int cx = c % w, cy = c / w; n++;
        if (cx < x0) x0 = cx; if (cx > x1) x1 = cx; if (cy < y0) y0 = cy; if (cy > y1) y1 = cy;
        for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) { int nx = cx + dx, ny = cy + dy;
          if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue; int k = ny * w + nx; if (m[k]) { m[k] = false; stack.Push(k); } } }
      int bw = x1 - x0 + 1, bh = y1 - y0 + 1; double a = (double)bw / bh;
      if (bw >= 14 && bh >= 12 && bw < w * 0.55 && bh < h * 0.55 && a > 0.45 && a < 2.6 && n > bw * bh * 0.38) found.Add(new Rectangle(x0, y0, bw, bh)); }
    found.Sort((q, r) => (r.Width * r.Height).CompareTo(q.Width * q.Height)); return found; }
  // A part of the photo, enlarged and turned.
  public static Bitmap Cut(Bitmap b, Rectangle r, double zoom, float angle) {
    int w = Math.Max(60, (int)(r.Width * zoom)), h = Math.Max(60, (int)(r.Height * zoom)); var o = new Bitmap(w, h, PixelFormat.Format24bppRgb);
    using (var g = Graphics.FromImage(o)) { g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
      g.TranslateTransform(w / 2f, h / 2f); g.RotateTransform(angle);
      g.DrawImage(b, new RectangleF(-w / 2f, -h / 2f, w, h), new RectangleF(r.X, r.Y, r.Width, r.Height), GraphicsUnit.Pixel); }
    return o; }
}
"@

function Read-Bitmap($Bitmap) {
    $file = [IO.Path]::GetTempFileName()
    try {
        $Bitmap.Save($file, [Drawing.Imaging.ImageFormat]::Bmp)
        $item = Wait-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync($file)) ([Windows.Storage.StorageFile])
        $stream = Wait-Result ($item.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        try {
            $decoder = Wait-Result ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
            $soft = Wait-Result ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
            (Wait-Result ($engine.RecognizeAsync($soft)) ([Windows.Media.Ocr.OcrResult])).Text
        } finally { $stream.Dispose() }
    } finally { Remove-Item $file -Force -ErrorAction Ignore }
}

$photos = @(); $found = New-Object Collections.ArrayList
function Add-Text($Kind, $Text) { if ("$Text".Trim()) { [void]$found.Add([pscustomobject]@{ kind = $Kind; text = "$Text" }) } }
try {
    if ($Folder) { $photos = @(Get-ChildItem $Folder -Filter *.jpg | ForEach-Object { New-Object Drawing.Bitmap $_.FullName }) }
    else {
        $web = New-Object Net.WebClient
        foreach ($url in @($Urls -split '\s+' | Where-Object { $_ -match '^https://[a-z0-9\-]+\.haraj\.com\.sa/' } | Select-Object -First 8)) {
            try { $photos += New-Object Drawing.Bitmap (New-Object IO.MemoryStream (, $web.DownloadData($url))) } catch {}
        }
    }
    $sure = '(?i)\bi[3579]\s?-\s?\d{4,5}|\d{1,2}th gen|ryzen\s\d\s\d{3,4}|apple m[1-5]|celeron|pentium'
    # Very large photos are made smaller, to save time.
    $photos = @(foreach ($b in $photos) { if ([Math]::Max($b.Width, $b.Height) -gt 2000) { [Blue]::Cut($b, (New-Object Drawing.Rectangle 0, 0, $b.Width, $b.Height), 2000 / [Math]::Max($b.Width, $b.Height), 0); $b.Dispose() } else { $b } })
    foreach ($b in $photos) { Add-Text 'photo' (Read-Bitmap $b) }
    if (-not ($found | Where-Object { $_.text -match $sure })) {
        foreach ($b in $photos) {
            foreach ($r in @([Blue]::Find($b) | Select-Object -First 7)) {
                if ($clock.Elapsed.TotalSeconds -gt $Seconds) { break }
                $side = [Math]::Max($r.Width, $r.Height)
                $big = New-Object Drawing.Rectangle ([int]($r.X - $side * 0.3)), ([int]($r.Y - $side * 0.3)), ([int]($r.Width + $side * 0.6)), ([int]($r.Height + $side * 0.6))
                foreach ($angle in 0, -12, 12, -25, 25, -40, 40) {
                    $cut = [Blue]::Cut($b, $big, 420 / $side, $angle)
                    try { $t = Read-Bitmap $cut } finally { $cut.Dispose() }
                    if ($t -match '(?i)c[o0]re|intel|inside|ultra|celeron|pentium') { Add-Text 'blue' $t }
                    if ($t -match '(?i)c[o0]re') { break }
                }
            }
        }
        foreach ($b in $photos) {
            $w = [int]($b.Width / 3 * 1.3); $h = [int]($b.Height / 3 * 1.3)
            foreach ($y in 0..2) { foreach ($x in 0..2) {
                if ($clock.Elapsed.TotalSeconds -gt $Seconds) { break }
                $part = New-Object Drawing.Rectangle ([Math]::Min([int]($x * $b.Width / 3), $b.Width - $w)), ([Math]::Min([int]($y * $b.Height / 3), $b.Height - $h)), $w, $h
                $cut = [Blue]::Cut($b, $part, [Math]::Min(3, 1700 / [Math]::Max($w, $h)), 0)
                try { Add-Text 'piece' (Read-Bitmap $cut) } finally { $cut.Dispose() }
            } }
        }
    }
} finally { $photos | ForEach-Object { $_.Dispose() } }
ConvertTo-Json -Compress @($found)