# Haraj search -> Telegram alerts. Works in Windows PowerShell 5.1 and PowerShell 7.
#   -DryRun      print messages instead of sending them
#   -ShowChatId  print your Telegram chat id (send your bot a message first)
param(
    [switch]$DryRun,
    [switch]$ShowChatId,
    [string]$StatePath = (Join-Path $PSScriptRoot 'seen.json')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

function Read-JsonFile($Path) {
    [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

# The token comes from environment variables (GitHub Secrets), or, on this
# computer only, from telegram.local.json in the folder above this one.
$token = $env:TELEGRAM_BOT_TOKEN
$chatId = $env:TELEGRAM_CHAT_ID
$localFile = Join-Path (Split-Path $PSScriptRoot -Parent) 'telegram.local.json'
if (-not $token -and (Test-Path $localFile)) {
    $local = Read-JsonFile $localFile
    $token = $local.token
    $chatId = $local.chatId
}

function Invoke-Telegram($Method, $Body) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress))
    try {
        Invoke-RestMethod -Method Post -Uri "https://api.telegram.org/bot$token/$Method" `
            -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 30
    } catch {
        # Never print the original error: it can contain the URL, and so the token.
        $code = 'no response'
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        throw "Telegram $Method failed ($code). Check the token and chat id."
    }
}

function Send-Alert($Text) {
    if ($DryRun) { Write-Output "----- message -----`n$Text"; return }
    Invoke-Telegram 'sendMessage' @{ chat_id = "$chatId"; text = $Text } | Out-Null
    Start-Sleep -Milliseconds 1100   # Telegram allows about 1 message a second per chat
}

if ($ShowChatId) {
    if (-not $token) {
        # Typed hidden, used once, and not saved anywhere.
        $typed = Read-Host 'Paste the bot token and press Enter (it stays hidden)' -AsSecureString
        $token = (New-Object Net.NetworkCredential '', $typed).Password.Trim()
        $token = [regex]::Match($token, '\d{6,}:[\w-]{30,}').Value   # also finds it inside BotFather's message
        if (-not $token) { Write-Host 'This is not the bot token. It looks like 123456789:ABC... - copy it from BotFather and run this again.'; return }
    }
    $chats = @((Invoke-Telegram 'getUpdates' @{}).result | Where-Object { $_.message } |
        ForEach-Object { $_.message.chat } | Sort-Object id -Unique)
    if (-not $chats) { throw 'No messages yet. Send your bot any message, then run this again.' }
    $chats | ForEach-Object { "chatId: $($_.id)   name: $($_.first_name) $($_.title)" }
    return
}

# On GitHub, before the chat id is known: send each person who wrote to the bot their own number.
# It goes through Telegram and is never printed, because the run log is public.
if ($env:GITHUB_ACTIONS -and $token -and -not $chatId) {
    if ($env:GITHUB_EVENT_NAME -ne 'workflow_dispatch') { Write-Output 'Waiting for the TELEGRAM_CHAT_ID secret.'; return }
    $people = @((Invoke-Telegram 'getUpdates' @{}).result | Where-Object { $_.message -and $_.message.chat.type -eq 'private' } |
        ForEach-Object { $_.message.chat.id } | Sort-Object -Unique)
    if (-not $people) { throw 'The bot has no messages yet. Send it any message in Telegram, then run this again.' }
    foreach ($chatId in $people) { Send-Alert "رقم المحادثة بتاعك (TELEGRAM_CHAT_ID):`n$chatId" }
    Write-Output 'The chat id was sent to you in Telegram.'
    return
}
if (-not $DryRun -and (-not $token -or -not $chatId)) {
    throw 'TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are required.'
}

# Haraj writes cities both ways (e.g. final heh or teh marbuta), so compare a simplified form.
function Get-PlainText($s) {
    (("$s" -replace '[أإآ]', 'ا') -replace 'ة', 'ه' -replace '[ىئ]', 'ي' -replace '\s+', ' ').Trim().ToLowerInvariant()
}

# Text for reading specs: lower case, Western digits, one form of alef.
function Get-SpecText($s) {
    $t = "$s".ToLowerInvariant() -replace '[أإآ]', 'ا' -replace 'ـ', ''
    for ($d = 0; $d -le 9; $d++) { $t = $t.Replace([string][char](0x0660 + $d), "$d") }
    $t
}

$laptopWords = 'لابتوب|لاب توب|laptop|notebook|نوت ?بوك|محمول|legion|ليجن|\brog\b|\btuf\b|nitro|نيترو|predator|omen|victus|katana|cyborg|\bloq\b|zephyrus|alienware|ideapad|vivobook|thinkpad'
$desktopWords = 'بي ?سي|\bpc\b|كيس|تجميع|مذربورد|ماذربورد|motherboard|مبرد مائي|بورسبلاي|باور سبلاي|power ?supply|desktop|مكتبي'

# Returns e.g. "i7-13620h", "other" when only other Intel Core models are named, or $null.
function Find-Cpu($t, $wanted) {
    $other = $null
    foreach ($m in [regex]::Matches($t, '(?:^|[^a-z0-9])(?:core\s*)?i\s?-?([3579])(?:\s?-?\s?\d{4,5}[a-z]{0,3})?(?![a-z0-9])')) {
        $start = [Math]::Max(0, $m.Index - 12)
        if ($t.Substring($start, $m.Index + 1 - $start) -match 'يعادل|مثل|بقوة|بقوه') { continue }   # "equal to an i5"
        if ($wanted -contains ('i' + $m.Groups[1].Value)) {
            return (($m.Value -replace '^[^a-z]+', '') -replace '\s+', '' -replace '^core', '')
        }
        $other = 'other'
    }
    $other
}

function Find-Gpu($t, $min, $max) {
    $patterns = @(
        '(?:rtx|gtx|nvidia|geforce|انفيديا|نفيديا|كرت|كارت|ار ?تي ?اكس)[^0-9]{0,25}?([2-5]0[5-9]0)(?![0-9])',
        '(?:^|[^0-9])([2-5]0[5-9]0)\s*(?:ti|rtx|super)(?![a-z])'
    )
    foreach ($p in $patterns) {
        foreach ($m in [regex]::Matches($t, $p)) {
            $n = [int]$m.Groups[1].Value
            if ($n -ge $min -and $n -le $max) { return $n }
        }
    }
    $null
}

# Returns the RAM in GB, $false when only sizes outside the range are named, or $null when none is.
function Find-Ram($t, $min, $max) {
    $patterns = @(
        '(?:رام|ram|ذاكره|ذاكرة|ميموري|memory)[^0-9]{0,15}(\d{1,2})(?![0-9])',
        '(?:^|[^0-9])(\d{1,2})\s*(?:gb|g|جيجا|جيقا|قيقا|جيغا|جيجابايت)?\s*(?:رام|ram)(?![a-z])'
    )
    $values = @()
    foreach ($p in $patterns) {
        foreach ($m in [regex]::Matches($t, $p)) {
            $g = $m.Groups[1]
            if ($t.Substring(0, $g.Index).TrimEnd() -match 'ddr$') { continue }   # "ddr4" is not 4GB
            $values += [int]$g.Value
        }
    }
    foreach ($v in $values) { if ($v -ge $min -and $v -le $max) { return $v } }
    if ($values.Count) { return $false }
    $null
}

function Get-HarajAds($Term) {
    $url = 'https://haraj.com.sa/search/' + [Uri]::EscapeDataString($Term) + '/'
    $response = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 40 -UserAgent 'Mozilla/5.0 (compatible; laptop-alert/1.0)'
    $html = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray())
    $m = [regex]::Match($html, '(?s)<script[^>]*id="json-ld-search-results"[^>]*>(.*?)</script>')
    if (-not $m.Success) { throw 'Haraj answered, but without search results (blocked, or the page changed).' }
    # Ads without a price have no city in the structured data, so read cities from the page itself.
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
        $found = [regex]::Match($html, '(?<!\d)' + $id.Substring(2) + ',(?:\\"|1[789]\d{8},)')   # a repeated title is left out of the data
        $at = $(if ($found.Success) { $found.Index } else { -1 })
        if ($at -ge 0) {
            $end = $html.IndexOf('\"' + $id + '/', $at, [StringComparison]::Ordinal)
            if ($end -gt 0 -and $end - $at -le 1500) {
                $p = [regex]::Match($html.Substring($at, $end - $at), ',(1[789]\d{8})(?=,)')
                if ($p.Success) { $posted = [long]$p.Groups[1].Value }
            }
        }
        [pscustomobject]@{
            Posted = $posted
            Id = $id
            Title = "$($item.name)".Trim()
            Text = "$($item.description)".Trim()
            City = $(if ($cityOf[$id]) { $cityOf[$id] } else { "$($item.offers.availableAtOrFrom.name)" })
            Price = [double]($item.offers.price -as [double])
        }
    }
}

function Get-Age($Posted) {
    $m = [Math]::Max(0, [Math]::Floor(([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $Posted) / 60))
    if ($m -lt 60) { return "من $m دقيقة" }
    if ($m -lt 1440) { return "من $([Math]::Floor($m / 60)) ساعة" }
    "من $([Math]::Floor($m / 1440)) يوم"
}

$config = Read-JsonFile (Join-Path $PSScriptRoot 'config.json')
$cities = @($config.cities | Where-Object { $_ } | ForEach-Object { Get-PlainText $_ })
$exclude = @($config.excludeWords | Where-Object { $_ } | ForEach-Object { Get-PlainText $_ })

$specs = $config.specs
$cpus = @($specs.cpus | ForEach-Object { "$_".ToLowerInvariant() })

# Returns the specs line for a wanted ad ('' when no spec filter is set), or $null to skip it.
function Get-Match($Ad) {
    if ($cities.Count -and $cities -notcontains (Get-PlainText $Ad.City)) { return $null }
    if ($Ad.Price -le 0) { if (-not $config.includeWithoutPrice) { return $null } }
    elseif ($config.maxPrice -and $Ad.Price -gt $config.maxPrice) { return $null }
    $all = Get-PlainText "$($Ad.Title) $($Ad.Text)"
    foreach ($word in $exclude) { if ($all.Contains($word)) { return $null } }
    if (-not $specs.enabled) { return '' }

    $title = Get-SpecText $Ad.Title
    $body = ((Get-SpecText $Ad.Text) -split 'كلمات (?:مفتاحي|دلالي|بحث)|keywords|tags\s*:')[0]   # drop keyword stuffing
    $t = "$title `n $body"
    if ($t -notmatch $laptopWords) { return $null }
    if ($t -match $desktopWords -and $title -notmatch $laptopWords) { return $null }
    $cpu = Find-Cpu $t $cpus
    if (-not $cpu -or $cpu -eq 'other') { return $null }
    $gpu = Find-Gpu $t $specs.gpuMin $specs.gpuMax
    if (-not $gpu) { return $null }
    $ram = Find-Ram $t $specs.ramMin $specs.ramMax
    if ($ram -is [bool]) { return $null }
    if ($null -eq $ram) {
        if (-not $specs.includeUnknownRam) { return $null }
        $ramText = 'الرام مش مذكور'
    } else { $ramText = "رام $($ram)GB" }
    "$cpu · RTX $gpu · $ramText"
}

$ads = @()
$problems = @()
foreach ($term in @($config.searches)) {
    try { $ads += @(Get-HarajAds $term) } catch { $problems += "$($term): $($_.Exception.Message)" }
}
$problems | ForEach-Object { Write-Warning $_ }
$ads = @($ads | Sort-Object Id -Unique)
if (-not $ads.Count) { throw 'No ads could be read from Haraj.' }

$firstRun = -not (Test-Path $StatePath)
$seen = New-Object 'System.Collections.Generic.List[string]'
if (-not $firstRun) { foreach ($id in (Read-JsonFile $StatePath).seen) { $seen.Add("$id") } }

$new = @($ads | Where-Object { -not $seen.Contains($_.Id) })
$sent = 0
try {
    if ($firstRun) {
        $summary = 'كل إعلانات: ' + (@($config.searches) -join '، ')
        if ($specs.enabled) {
            $summary = "لابتوبات $(($specs.cpus) -join ' أو ') · RTX من $($specs.gpuMin) لـ $($specs.gpuMax) · رام من $($specs.ramMin) لـ $($specs.ramMax)GB"
        }
        if ($cities.Count) { $summary += "`n📍 " + (@($config.cities) -join '، ') }
        Send-Alert "✅ تنبيهات حراج اشتغلت. هبعتلك الإعلانات الجديدة بس:`n$summary"
        foreach ($ad in $new) { $seen.Add($ad.Id) }
    } else {
        foreach ($ad in $new) {
            $match = Get-Match $ad
            # An old ad that was only renewed is not a new laptop.
            if ($ad.Posted -and [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $ad.Posted -gt 86400) { $match = $null }
            if ($null -ne $match) {
                $price = 'غير محدد'
                if ($ad.Price -gt 0) { $price = $ad.Price.ToString('N0', [Globalization.CultureInfo]::InvariantCulture) + ' ريال' }
                $text = ($ad.Text -replace '\s+', ' ')
                if ($text.Length -gt 300) { $text = $text.Substring(0, 300) + '…' }
                $specLine = ''
                if ($match) { $specLine = "`n⚙️ $match" }
                $ageLine = ''
                if ($ad.Posted) { $ageLine = "`n🕒 منشور $(Get-Age $ad.Posted)" }
                Send-Alert "💻 $($ad.Title)$specLine`n💰 $price`n📍 $($ad.City)$ageLine`n`n$text`n`nhttps://haraj.com.sa/$($ad.Id)/"
                $sent++
            }
            $seen.Add($ad.Id)   # only after a successful send, so a failure is retried
        }
    }
} finally {
    # Write only when something changed, so GitHub gets no empty commits.
    if ($seen.Count -and $new.Count) {
        $keep = @($seen | Select-Object -Last 2000)
        [IO.File]::WriteAllText($StatePath, (@{ seen = $keep } | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    }
}
Write-Output "ads read: $($ads.Count), new: $($new.Count), sent: $sent, first run: $firstRun"
