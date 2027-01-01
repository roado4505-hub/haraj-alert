# Land-surveying jobs in Saudi Arabia (Haraj, Jobs-Arab, LinkedKSA, Sabbar) -> Telegram alerts.
# Works in Windows PowerShell 5.1 and PowerShell 7. Keep this file as UTF-8 with BOM.
#   -DryRun   print messages instead of sending them, and save nothing
#   -Explain  also list every ad that was read and whether it was wanted
#   -Test     send one sample message, clearly marked as a test, and stop
param(
    [switch]$DryRun,
    [switch]$Explain,
    [switch]$Test,
    [string]$StatePath = (Join-Path $PSScriptRoot 'seen.json')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

function Read-JsonFile($Path) {
    [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

$token = $env:TELEGRAM_BOT_TOKEN
$chatId = $env:TELEGRAM_CHAT_ID
if (-not $DryRun -and (-not $token -or -not $chatId)) {
    throw 'TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are required.'
}

function Send-Alert($Text, $Buttons) {
    if ($DryRun) { Write-Host "----- message -----`n$Text"; $Buttons | Where-Object { $_ } | ForEach-Object { Write-Host "   [button] $($_.text) $($_.url)" }; return }
    $message = @{ chat_id = "$chatId"; text = $Text; disable_web_page_preview = $true }
    if ($Buttons) { $message.reply_markup = @{ inline_keyboard = @($Buttons | ForEach-Object { ,@($_) }) } }   # one button a row
    $body = $message | ConvertTo-Json -Compress -Depth 6
    try {
        Invoke-RestMethod -Method Post -Uri "https://api.telegram.org/bot$token/sendMessage" `
            -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 30 | Out-Null
    } catch {
        # Never print the original error: it can contain the URL, and so the token.
        $code = 'no response'
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        throw "Telegram sendMessage failed ($code). Check the token and chat id."
    }
    Start-Sleep -Milliseconds 1100   # Telegram allows about 1 message a second per chat
}

function Get-Page($Url) {
    $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 40 -UserAgent 'Mozilla/5.0 (compatible; survey-job-alert/1.0)'
    [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
}

# HTML -> one line of plain text.
function Get-CleanText($Html) {
    $t = [Net.WebUtility]::HtmlDecode([Net.WebUtility]::HtmlDecode(("$Html" -replace '(?s)<[^>]+>', ' ')))
    ($t -replace '\s+', ' ').Trim()
}

# One spelling for comparing: alef, teh marbuta, yeh, no diacritics.
function Get-PlainText($s) {
    (("$s" -replace '[\u064B-\u0652\u0640]', '' -replace '[أإآ]', 'ا') -replace 'ة', 'ه' -replace '[ىئ]', 'ي' -replace '\s+', ' ').Trim().ToLowerInvariant()
}

function Get-HarajAds($Term) {
    $html = Get-Page ('https://haraj.com.sa/search/' + [Uri]::EscapeDataString($Term) + '/')
    $m = [regex]::Match($html, '(?s)<script[^>]*id="json-ld-search-results"[^>]*>(.*?)</script>')
    if (-not $m.Success) { throw 'no search results in the page (blocked, or the page changed)' }
    $cityOf = @{}
    foreach ($block in ($html -split 'data-test-postid="' | Select-Object -Skip 1)) {
        $b = [regex]::Match($block, '(?s)^(\d+)".*?href="/city/([^"]+)"')
        if ($b.Success) { $cityOf['11' + $b.Groups[1].Value] = [Uri]::UnescapeDataString($b.Groups[2].Value) }
    }
    foreach ($entry in ($m.Groups[1].Value | ConvertFrom-Json).mainEntity.itemListElement) {
        $item = $entry.item
        $id = [regex]::Match("$($item.url)", 'haraj\.com\.sa/(\d+)').Groups[1].Value
        if (-not $id) { continue }
        # The page's data holds the posting time (Unix seconds) between the ad's id and its address.
        $posted = 0L
        $found = [regex]::Match($html, '(?<!\d)' + $id.Substring(2) + ',(?:\\"|1[789]\d{8},)')
        if ($found.Success) {
            $end = $html.IndexOf('\"' + $id + '/', $found.Index, [StringComparison]::Ordinal)
            if ($end -gt 0 -and $end - $found.Index -le 1500) {
                $p = [regex]::Match($html.Substring($found.Index, $end - $found.Index), ',(1[789]\d{8})(?=,)')
                if ($p.Success) { $posted = [long]$p.Groups[1].Value }
            }
        }
        [pscustomobject]@{
            Id = "haraj-$id"; Source = 'حراج'; Title = Get-CleanText $item.name; Company = ''
            City = $(if ($cityOf[$id]) { $cityOf[$id] } else { "$($item.offers.availableAtOrFrom.name)" })
            Text = Get-CleanText $item.description; Posted = $posted; Url = "https://haraj.com.sa/$id/"
        }
    }
}

function Get-RssJobs($Url) {
    $xml = New-Object Xml.XmlDocument
    $xml.XmlResolver = $null   # never load anything the feed points to
    $xml.LoadXml((Get-Page $Url).TrimStart([char]0xFEFF).Trim())
    $source = $(if ($Url -match 'jobs-arab') { 'جوبس عرب' } elseif ($Url -match 'linkedksa') { 'LinkedKSA' } else { ([Uri]$Url).Host })
    foreach ($item in $xml.SelectNodes('//channel/item')) {
        $link = "$($item.SelectSingleNode('link').InnerText)".Trim()
        $body = $item.SelectSingleNode('*[local-name()="encoded"]')
        if (-not $body) { $body = $item.SelectSingleNode('description') }
        $date = [DateTimeOffset]::MinValue
        $ok = [DateTimeOffset]::TryParse("$($item.SelectSingleNode('pubDate').InnerText)", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$date)
        [pscustomobject]@{
            Id = $link; Source = $source; Title = Get-CleanText $item.SelectSingleNode('title').InnerText; Company = ''; City = ''
            Text = Get-CleanText $body.InnerText; Posted = $(if ($ok) { $date.ToUnixTimeSeconds() } else { 0L }); Url = $link
        }
    }
}

function Get-SabbarJobs($Url) {
    $list = $null
    foreach ($m in [regex]::Matches((Get-Page $Url), '(?s)<script[^>]*ld\+json[^>]*>(.*?)</script>')) {
        $data = $null
        try { $data = $m.Groups[1].Value | ConvertFrom-Json } catch { continue }
        foreach ($d in @($data) + @($data.'@graph')) { if ($d.itemListElement -and "$($d.itemListElement[0].url)" -match '/id-') { $list = $d.itemListElement } }
    }
    if (-not $list) { throw 'no jobs in the page (the page changed)' }
    foreach ($j in $list) {
        [pscustomobject]@{
            Id = 'sabbar-' + [regex]::Match($j.url, 'id-([\w-]+)').Groups[1].Value; Source = 'سبّار'; Title = Get-CleanText $j.name
            Company = ''; City = ''; Text = Get-CleanText $j.description; Posted = 0L; Url = ([Uri]::new([Uri]'https://sabbar.com', "$($j.url)")).AbsoluteUri
        }
    }
}
$config = Read-JsonFile (Join-Path $PSScriptRoot 'config.json')
$cities = @($config.cities | Where-Object { $_ } | ForEach-Object { Get-PlainText $_ })
$exclude = @($config.excludeWords | Where-Object { $_ } | ForEach-Object { Get-PlainText $_ })

# "مساح" (the person), not "مساحة" (area), which is "مساحه" after Get-PlainText.
$surveyor = '(?:(?<![\u0621-\u064A])(?:ال|لل|ل|و)?مساح(?:ين|ا)?(?![\u0621-\u064A])|(?:مهندس|مهندسين|فني|فنيين|فرقه|مشرف) (?:ال)?مساحه|رفع (?:ال)?مساحي|(?:اعمال|الاعمال) (?:ال)?مساحيه|\bsurveyors?\b)'
$notSurveying = 'رمل|حراث|محراث|حرث|لياسه'
$surveyEnglish = '\b(?:land |site |topographic )?survey(?:or|ors)\b|\bsurvey(?:ing)? (?:engineer|technician|manager)|geomatic|geodetic'
$quantity = 'quantity survey\w*|survey\w* quantity|(?:مهندس |حاسب |مساح |مساحه |مساحي )?(?:ال)?(?:مساح|مساحه|مسح|حساب|حصر) (?:ال)?كميات|cost survey\w*'
# Someone asking for a surveyor: "wanted / we need / looking for", but not "looking for work".
$asking = '(?<![\u0621-\u064A])(?:مطلوب|مطلوبين|نحتاج|احتاج|محتاج|محتاجين|بحاجه|ابغي|ابغا|نبغي|ابي|نبحث عن|ابحث عن|تبحث شركه|نطلب|تطلب|يطلب|تعلن|يعلن|نرغب|ترغب|يرغب|شاغر|شاغره|توظيف|hiring|wanted|needed)(?! (?:عن )?(?:عمل|شغل|وظيف|فرص))'
$seekingWork = '(?:بحث|ابحث|يبحث|باحث|طلب|مطلوب|ابغي|اتقدم|ارغب|احتاج) (?:عن |الي |في |ل)?(?:ال)?(?:عمل|شغل|وظيف|فرص)'

function Test-Wanted($Ad) {
    $title = Get-PlainText $Ad.Title
    $all = "$title . " + (Get-PlainText $Ad.Text)
    foreach ($word in $exclude) { if ($all.Contains($word)) { return $false } }
    if ($cities.Count) {
        $city = $(if ($Ad.City) { Get-PlainText $Ad.City } else { $all })
        if (-not @($cities | Where-Object { $city.Contains($_) }).Count) { return $false }
    }
    if ($Ad.Source -eq 'حراج') {
        # Most Haraj ads here are surveyors offering themselves, so require a request.
        return ($title -notmatch $notSurveying) -and ($all -notmatch $seekingWork) -and
            ($all -match "$asking[^.؟?]{0,60}?$surveyor" -or $title -match "$surveyor[^.]{0,20}(?:مطلوب|شاغر)")
    }
    # Job sites list companies only. A quantity surveyor counts costs; that is another job.
    if ($Ad.Source -eq 'LinkedKSA') { return (($all -replace $quantity, ' ') -match "$surveyor|$surveyEnglish") }   # one post lists many jobs
    ($title -replace $quantity, ' ') -match "$surveyor|$surveyEnglish"
}

# LinkedKSA posts are long, so show the part about surveying.
function Get-Excerpt($Ad) {
    $text = $Ad.Text
    if ($Ad.Source -eq 'LinkedKSA') {
        foreach ($m in [regex]::Matches($text, '(?i)مس[ّ]?اح(?!ات|ه|ة)|(?:مهندس|فني) (?:ال)?مساحة|\bsurvey(?:or|ing)')) {
            $start = [Math]::Max(0, $m.Index - 60)
            $piece = $text.Substring($start, [Math]::Min(350, $text.Length - $start))
            if ((Get-PlainText $piece) -notmatch $quantity) { return "…$piece…" }
        }
    }
    if ($text.Length -gt 600) { return $text.Substring(0, 600) + '…' }
    $text
}
# Buttons only prepare the application; the person reads the ad and sends it.
function Get-ApplyButtons($Ad) {
    $buttons = @(@{ text = 'افتح الإعلان وقدّم'; url = $Ad.Url })
    $reply = "$($config.applyMessage)".Trim()
    $digits = $Ad.Text
    for ($d = 0; $d -le 9; $d++) { $digits = $digits.Replace([string][char](0x0660 + $d), "$d") }
    $phone = [regex]::Match($digits, '(?<!\d)(?:\+?966|00966|0)?(5\d{8})(?!\d)').Groups[1].Value
    if ($phone) { $buttons += @{ text = 'واتساب بالرسالة الجاهزة'; url = "https://wa.me/966$phone`?text=" + [Uri]::EscapeDataString($reply) } }
    if ($reply -and $reply.Length -le 256) { $buttons += @{ text = 'انسخ الرسالة'; copy_text = @{ text = $reply } } }
    $buttons
}

function Get-Age($Posted) {
    $m = [Math]::Max(0, [Math]::Floor(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Posted) / 60))
    if ($m -lt 60) { return "من $m دقيقة" }
    if ($m -lt 1440) { return "من $([Math]::Floor($m / 60)) ساعة" }
    "من $([Math]::Floor($m / 1440)) يوم"
}

if ($Test) {
    # No phone number here: WhatsApp then asks which chat to send to, so nobody is messaged by mistake.
    $sample = [pscustomobject]@{ Source = 'تجربة'; Text = ''; Url = 'https://haraj.com.sa/search/' + [Uri]::EscapeDataString('مساح') + '/' }
    $buttons = @(Get-ApplyButtons $sample)
    $whatsapp = @{ text = 'واتساب بالرسالة الجاهزة'; url = 'https://wa.me/?text=' + [Uri]::EscapeDataString("$($config.applyMessage)".Trim()) }
    $buttons = @($buttons[0], $whatsapp) + @($buttons | Select-Object -Skip 1)
    Send-Alert "🧪 تجربة - دي مش وظيفة حقيقية`n`n📐 مطلوب مساح عام لمشروع طرق`n📍 مكة`n🕒 منشور من 5 دقيقة`n`nجرّب الأزرار:`n1) واتساب: اختار شات نفسك أو حد تعرفه، وشوف الرسالة.`n2) انسخ الرسالة: الزقها في أي مكان.`n3) افتح الإعلان: هنا بيفتح بحث حراج، وفي الفرصة الحقيقية بيفتح الإعلان نفسه." $buttons
    Write-Output 'test message sent'
    return
}

$ads = @()
$failed = 0
$sources = @($config.harajSearches | ForEach-Object { ,@('Get-HarajAds', $_) }) +
    @($config.rssFeeds | ForEach-Object { ,@('Get-RssJobs', $_) }) +
    @($config.sabbarPages | ForEach-Object { ,@('Get-SabbarJobs', $_) })
foreach ($s in $sources) {
    try {
        $got = @(& $s[0] $s[1])
        $ads += $got
        Write-Output "$($s[0]) read $($got.Count)"
    } catch { $failed++; Write-Warning "$($s[0]) $($s[1]): $($_.Exception.Message)" }
}
$ads = @($ads | Sort-Object Id -Unique | Sort-Object Posted -Descending)
$firstRun = -not (Test-Path $StatePath)
$seen = New-Object 'System.Collections.Generic.List[string]'
$lastMessage = 0L
if (-not $firstRun) {
    $state = Read-JsonFile $StatePath
    foreach ($id in $state.seen) { $seen.Add("$id") }
    $lastMessage = [long]$state.lastMessage
}
$savedMessage = $lastMessage

$oldest = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 86400 * $config.maxAgeDays
$new = @($ads | Where-Object { -not $seen.Contains($_.Id) })
$sent = 0
try {
    if ($firstRun) {
        Send-Alert "✅ تنبيهات شغل المساحة اشتغلت.`nبدوّر في: حراج، جوبس عرب، LinkedKSA، سبّار.`nهبعتلك المتاح دلوقتي، وبعدها الجديد بس."
    }
    # Silence should never look like a stopped bot: after a day without a message, say what is going on.
    function Send-Status {
        $now = [DateTimeOffset]::UtcNow
        $quiet = $now.ToUnixTimeSeconds() - $script:lastMessage
        if ($quiet -lt 86400 -or ($script:lastMessage -and ($now.Hour -lt 5 -or $now.Hour -ge 19))) { return }   # 8am to 10pm in Saudi Arabia
        if (-not $ads.Count) { Send-Alert '⚠️ البوت شغال، بس مش قادر يقرا مواقع الشغل دلوقتي. هيفضل يحاول لوحده.' }
        else {
            $text = "✅ البوت شغال وبيدوّر. مفيش وظايف مساحة جديدة $(if ($script:lastMessage) { 'من آخر رسالة' } else { 'دلوقتي' })، وأول ما تنزل وظيفة هتوصلك."
            if ($failed) { $text += "`n⚠️ فيه $failed من $($sources.Count) عمليات بحث مش شغالة دلوقتي." }
            Send-Alert $text
        }
        $script:lastMessage = $now.ToUnixTimeSeconds()
    }
    foreach ($ad in $new) {
        $wanted = (Test-Wanted $ad) -and (-not $ad.Posted -or $ad.Posted -ge $oldest)
        if ($Explain) { Write-Host "$(if ($wanted) { 'YES' } else { ' no' }) [$($ad.Source)|$($ad.City)|$(if ($ad.Posted) { Get-Age $ad.Posted })] $($ad.Title)" }
        if ($wanted) {
            if ($sent -ge $config.maxPerRun) { continue }   # the rest go out on the next run
            $lines = @("📐 $($ad.Title)")
            if ($ad.Company) { $lines += "🏢 $($ad.Company)" }
            if ($ad.City) { $lines += "📍 $($ad.City)" }
            if ($ad.Posted) { $lines += "🕒 منشور $(Get-Age $ad.Posted)" }
            $lines += "🌐 $($ad.Source)"
            $text = Get-Excerpt $ad
            if ($text) { $lines += "`n$text" }
            $email = [regex]::Match($ad.Text, "[\w.+-]+@[\w-]+(?:\.[\w-]+)+").Value
            if ($email) { $lines += "`n✉️ $email" }
            $lines += "`n$($ad.Url)"
            Send-Alert ($lines -join "`n") (Get-ApplyButtons $ad)
            $sent++
            $lastMessage = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        }
        $seen.Add($ad.Id)   # only after a successful send, so a failure is retried
    }
    Send-Status
} finally {
    if (-not $DryRun -and $seen.Count -and ($new.Count -or $lastMessage -ne $savedMessage)) {
        $keep = @($seen | Select-Object -Last 3000)
        [IO.File]::WriteAllText($StatePath, (@{ seen = $keep; lastMessage = $lastMessage } | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    }
}
Write-Output "ads read: $($ads.Count), new: $($new.Count), sent: $sent, failed sources: $failed, first run: $firstRun"
