# Haraj search -> Telegram alerts. Works in Windows PowerShell 5.1 and PowerShell 7.
# The rules are in laptop-rules.ps1. Your prices come from the LAPTOP_RULES secret (or laptop-rules.json on this computer).
# It only reads Haraj. A seller's message is handed to you after you press "موافق" under the ad (or type
# "موافق <number>"); you send it yourself.
# Other people can watch the ads, without your prices, after they press Start and you agree (see "people who watch").
#   -DryRun      print messages instead of sending them, and save nothing
#   -Listen N    wait N seconds for your replies instead of checking Haraj
#   -ShowChatId  print your Telegram chat id (send your bot a message first)
param(
    [switch]$DryRun,
    [switch]$ShowChatId,
    [int]$Listen = 0,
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
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress -Depth 6))
    try {
        Invoke-RestMethod -Method Post -Uri "https://api.telegram.org/bot$token/$Method" `
            -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 60
    } catch {
        # Never print the original error: it can contain the URL, and so the token.
        $code = 'no response'
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        throw "Telegram $Method failed ($code). Check the token and chat id."
    }
}

function Send-Alert($Text, $Buttons, $To = $chatId) {
    if ($DryRun) { Write-Host "----- message -----`n$Text"; return }
    $message = @{ chat_id = "$To"; text = $Text }
    if ($Buttons) { $message.reply_markup = @{ inline_keyboard = @($Buttons | ForEach-Object { ,@($_) }) } }   # each item is a button, or a row of them
    Invoke-Telegram 'sendMessage' $message | Out-Null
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

function Get-HarajAds($Term, $City) {
    $url = 'https://haraj.com.sa/search/' + [Uri]::EscapeDataString($Term) + '/'
    if ($City) { $url += 'city/' + [Uri]::EscapeDataString($City) + '/' }   # Haraj's own spelling, as Get-PlainText gives it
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

. (Join-Path $PSScriptRoot 'laptop-rules.ps1')
$config = Read-JsonFile (Join-Path $PSScriptRoot 'config.json')
$cities = @($config.cities | Where-Object { $_ } | ForEach-Object { Get-PlainText $_ })
$rulesFile = Join-Path $PSScriptRoot 'laptop-rules.json'
if ($env:LAPTOP_RULES) { $rules = $env:LAPTOP_RULES | ConvertFrom-Json }
elseif (Test-Path $rulesFile) { $rules = Read-JsonFile $rulesFile }
if (-not $rules.withCard -or -not $rules.noCard -or -not $rules.mac) { throw 'The LAPTOP_RULES secret is missing or incomplete.' }

# ---------- saved state ----------
# The repository is public, so offers and messages are saved encrypted with a key made from the bot token.
function Get-Aes {
    $aes = [Security.Cryptography.Aes]::Create()
    $sha = [Security.Cryptography.SHA256]::Create()
    $aes.Key = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("laptop-book:$token"))
    $aes
}
function Protect-Text($Text) {
    $aes = Get-Aes; $aes.GenerateIV()
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    [Convert]::ToBase64String($aes.IV + $aes.CreateEncryptor().TransformFinalBlock($bytes, 0, $bytes.Length))
}
function Unprotect-Text($Saved) {
    $all = [Convert]::FromBase64String($Saved); $aes = Get-Aes
    $aes.IV = [byte[]]$all[0..15]
    [Text.Encoding]::UTF8.GetString($aes.CreateDecryptor().TransformFinalBlock($all, 16, $all.Length - 16))
}

$rulesVersion = 4   # raise it after changing the rules, to check the last day's ads again
$firstRun = -not (Test-Path $StatePath)
$seen = New-Object 'System.Collections.Generic.List[string]'
$book = @{}; $people = @{}; $next = 1; $offset = 0L
if (-not $firstRun) {
    $saved = Read-JsonFile $StatePath
    foreach ($id in $saved.seen) { $seen.Add("$id") }
    if ($saved.next) { $next = [int]$saved.next }
    if ($saved.offset) { $offset = [long]$saved.offset }
    if ($saved.book) {
        try {
            foreach ($entry in (Unprotect-Text $saved.book | ConvertFrom-Json).PSObject.Properties) {
                $v = $entry.Value
                $book[$entry.Name] = @{ id = $v.id; name = $v.name; message = $v.message; status = $v.status; approved = $v.approved; card = $v.card }
            }
        } catch { Write-Warning 'The saved messages could not be opened (was the bot token changed?). Starting a new list.' }
    }
    if ($saved.people) {
        try { foreach ($entry in (Unprotect-Text $saved.people | ConvertFrom-Json).PSObject.Properties) { $people[$entry.Name] = @{ name = $entry.Value.name; status = $entry.Value.status; asks = [int]$entry.Value.asks } } }
        catch { Write-Warning 'The saved list of people could not be opened.' }
    }
    # The list was made by older rules: read those ads once more, except the ones already sent with a number.
    if ($saved.rules -ne $rulesVersion) { $seen.Clear(); foreach ($item in $book.Values) { $seen.Add("$($item.id)") } }
}
function Save-State([switch]$Urgent) {
    if ($DryRun) { return }
    foreach ($old in @($book.Keys | Sort-Object { [int]$_ } -Descending | Select-Object -Skip 300)) { $book.Remove($old) }
    $state = [ordered]@{ seen = @($seen | Select-Object -Last 5000); next = $next; offset = $offset; rules = $rulesVersion }
    if ($book.Count) { $state.book = Protect-Text ($book | ConvertTo-Json -Compress -Depth 4) }
    if ($people.Count) { $state.people = Protect-Text ($people | ConvertTo-Json -Compress -Depth 4) }
    [IO.File]::WriteAllText($StatePath, ($state | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    if ($Urgent) { [IO.File]::WriteAllText((Join-Path (Split-Path $StatePath) 'save-now'), '') }   # the workflow then saves to GitHub at once
}

# ---------- your replies ----------
# A button carries a mark of the exact text above it, so an old button cannot approve a text that changed since.
function Get-Mark($Text) {
    $hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))
    -join ($hash[0..5] | ForEach-Object { $_.ToString('x2') })
}
function Get-AskButtons($Number, $Item) {
    $mark = Get-Mark $Item.message
    , @(@{ text = "✅ موافق $Number"; callback_data = "ok:$($Number):$mark" }, @{ text = "🚫 ارفض $Number"; callback_data = "no:$($Number):$mark" })
    @{ text = $(if ($Item.message -match 'آخذه بـ') { '✏️ عدّل السعر' } else { '✏️ حدّد سعرك' }); callback_data = "edit:$($Number):$mark" }
    @{ text = 'افتح الإعلان'; url = "https://haraj.com.sa/$($Item.id)/" }
}

# ---------- people who watch ----------
# $people: Telegram id -> @{ name; status }, status = asked / invited (you shared their contact) / watching / refused.
# Nobody starts watching without your button or your invitation.
# They get the ad without your offer, your maximum, the notes or the message, and their presses and texts approve nothing.
function Get-ViewerCard($r, $Age) {
    $none = 'غير مذكور'
    @(
        if ($r.Warning) { $r.Warning }
        "💻 $($r.Name)"
        ''
        "الحالة: $($r.State)"
        "المعالج: $($r.Cpu)"
        "كارت الشاشة: $($r.Card)"
        "الرام والتخزين: $(if ($r.Ram) { $r.Ram } else { $none }) / $(if ($r.Disk) { $r.Disk } else { $none })"
        "المدينة: $(if ($r.City) { $r.City } else { $none })"
        if ($Age) { "تاريخ الإعلان: $Age" }
        "السعر المعروض: $(if ($r.Price) { Format-Money $r.Price } else { $none })"
        "التفاوض: $($r.Talk)"
    ) -join "`n"
}
function Send-ToViewers($Text, $Buttons) {   # returns how many people got it
    $reached = 0
    foreach ($id in @($people.Keys | Where-Object { $people[$_].status -eq 'watching' })) {
        try { Send-Alert $Text $Buttons $id; $reached++ }
        catch {   # one person's problem must not stop your alerts; 403 = they blocked the bot
            if ($_.Exception.Message -match '\(403\)') { $people.Remove($id) }
            Write-Warning 'An alert did not reach one of the people watching.'
        }
    }
    $reached
}
# A message from someone who is not you. Whatever it says, it can only ask to watch, or stop watching.
function Read-Stranger($m) {
    $id = "$($m.from.id)"
    if ($m.chat.type -ne 'private' -or $m.from.is_bot -or $id -notmatch '^\d+$' -or "$($m.chat.id)" -ne $id) { return }
    if ($m.text -match '^/stop\b' -and $people[$id].status -eq 'watching') {
        $name = $people[$id].name; $people.Remove($id)
        try { Send-Alert 'تمام، مش هيوصلك إعلانات تاني. لو رجعت في رأيك ابعت /start' $null $id } catch {}
        Send-Alert "👤 $name وقف متابعة الإعلانات."
        return
    }
    $person = $people[$id]
    if ($person.status -eq 'invited') { Set-Viewer 'add' $id; return }
    if ($person.status -eq 'watching') { if ($m.text -match '^/start\b') { Send-Alert '✅ إنت متضاف بالفعل. الإعلانات الجديدة هتوصلك هنا.' $null $id }; return }
    if ($person.status -eq 'refused' -or $person.asks -ge 3 -or (-not $person -and $people.Count -ge 30)) { return }   # up to 3 requests each
    $name = ("$($m.from.first_name) $($m.from.last_name)" -replace '[\s\p{C}]+', ' ').Trim(); if ($name.Length -gt 40) { $name = $name.Substring(0, 40) }
    if (-not $name) { $name = 'بدون اسم' }
    if ($m.from.username) { $name += " (@$($m.from.username))" }
    Send-Alert "👤 شخص طالب يشوف الإعلانات:`n$name`n`nلو وافقت هيوصله الإعلانات المطابقة من غير أسعارك. لو مش عارفه ارفض." (, @(@{ text = '✅ ضيفه'; callback_data = "add:$id" }, @{ text = '🚫 ارفض'; callback_data = "refuse:$id" }))
    $people[$id] = @{ name = $name; status = 'asked'; asks = 1 + [int]$person.asks }
    try { Send-Alert 'طلبك وصل لصاحب البوت. أول ما يوافق هتوصلك الإعلانات هنا.' $null $id } catch {}
}
# Your decision about a person.
function Set-Viewer($Verb, $Id) {
    $person = $people[$Id]
    if (-not $person) { Send-Alert 'الشخص ده مش في القايمة. خليه يبعت /start للبوت تاني.'; return }
    if ($Verb -eq 'add') {
        if ($person.status -ne 'watching') {
            $person.status = 'watching'
            try { Send-Alert "✅ اتضفت. هتوصلك إعلانات اللابتوبات الجديدة هنا.`nعشان توقفها ابعت /stop" $null $Id } catch {}
        }
        Send-Alert "✅ $($person.name) بقى يشوف الإعلانات الجديدة." @(@{ text = '🗑 شيله'; callback_data = "remove:$Id" })
    } elseif ($Verb -eq 'refuse') { $person.status = 'refused'; Send-Alert "🚫 اترفض: $($person.name)" @(@{ text = '↩️ رجعت في رأيي، ضيفه'; callback_data = "add:$Id" }) }
    else { $people.Remove($Id); Send-Alert "🗑 اتشال: $($person.name). مش هيوصله إعلانات." }
}
# You shared someone's contact card with the bot.
function Add-Contact($Contact) {
    $id = "$($Contact.user_id)"; $name = ("$($Contact.first_name) $($Contact.last_name)" -replace '[\s\p{C}]+', ' ').Trim()
    if ($id -notmatch '^\d+$') { Send-Alert 'الرقم ده مش ظاهرلي كحساب تليجرام. خليه يفتح البوت ويبعت أي رسالة، وهيوصلك طلبه هنا.'; return }
    if ($id -eq "$chatId") { return }
    if ($people[$id]) { Set-Viewer 'add' $id; return }
    $people[$id] = @{ name = $name; status = 'invited'; asks = 0 }
    Send-Alert "👤 سجلت $name. فاضل يفتح البوت ويدوس Start أو يبعت أي رسالة، وهيتضاف على طول." @(@{ text = '🗑 شيله'; callback_data = "remove:$id" })
}
# "ابعت 64": shows the people watching an ad that was sent before they joined.
function Send-Again($Number) {
    $n = "$([int]$Number)"; $item = $book[$n]
    if (-not $item) { Send-Alert "مفيش إعلان برقم $n."; return }
    if (-not @($people.Values | Where-Object { $_.status -eq 'watching' }).Count) { Send-Alert 'مفيش حد متضاف لسه. ضيف الشخص الأول، وبعدها ابعت الأمر تاني.'; return }
    $card = $(if ($item.card) { $item.card } else { "💻 $($item.name)`n`nافتح الإعلان عشان تشوف التفاصيل والسعر." })
    $reached = Send-ToViewers $card @(@{ text = 'افتح الإعلان'; url = "https://haraj.com.sa/$($item.id)/" })
    Send-Alert $(if ($reached) { "📤 إعلان $n اتبعت للمشاهدين ($reached)." } else { "إعلان $n ماوصلش لحد. ممكن يكون الشخص قفل البوت." })
}
function Show-Viewers {
    $ids = @($people.Keys | Where-Object { $people[$_].status -eq 'watching' })
    if (-not $ids.Count) { Send-Alert 'مفيش حد بيشوف الإعلانات غيرك. عشان تضيف حد، ابعتله رابط البوت وخليه يدوس Start.'; return }
    Send-Alert "👥 اللي بيشوفوا الإعلانات: $($ids.Count)`nدوس على الاسم عشان تشيله." @($ids | ForEach-Object { @{ text = "🗑 $($people[$_].name)"; callback_data = "remove:$_" } })
}

function Read-Replies($WaitSeconds) {
    $updates = @((Invoke-Telegram 'getUpdates' @{ offset = $offset; timeout = $WaitSeconds; allowed_updates = @('message', 'callback_query') }).result | Where-Object { $_ })
    foreach ($u in $updates) {
        $script:offset = [long]$u.update_id + 1
        $press = $u.callback_query
        $reply = $null; $kind = 'you'
        if ($press) {
            $kind = 'a button'
            # Stops the button's spinner. It fails when the press is old; the press still counts.
            try { Invoke-Telegram 'answerCallbackQuery' @{ callback_query_id = "$($press.id)" } | Out-Null } catch {}
            if ("$($press.from.id)" -eq "$chatId" -and $press.data -match '^(ok|no|edit):(\d+):(\w+)$') {
                $verb = $Matches[1]; $n = $Matches[2]; $mark = $Matches[3]
                if ($book[$n] -and (Get-Mark $book[$n].message) -ne $mark) { Send-Alert "رسالة $n اتعدلت بعد الزرار ده. استخدم الزرار اللي تحت آخر نسخة منها." }
                elseif ($verb -eq 'edit') { Send-Alert "اكتب السعر الجديد بالشكل ده:`n`nعدّل $n إلى 1700" }
                else { $reply = Read-Approval $book "$(if ($verb -eq 'ok') { 'موافق' } else { 'ارفض' }) $n" $press.from.id $chatId }
            }
            elseif ("$($press.from.id)" -eq "$chatId" -and $press.data -match '^(add|refuse|remove):(\d+)$') { Set-Viewer $Matches[1] $Matches[2] }
        } else {
            $m = $u.message
            $forwarded = [bool]($m.forward_origin -or $m.forward_date -or $m.via_bot)
            if ("$($m.from.id)" -ne "$chatId") { Read-Stranger $m; $kind = 'someone else' }
            elseif ($m.contact -and -not $forwarded) { Add-Contact $m.contact; $kind = 'you, a contact' }
            elseif ($m.text -and "$($m.chat.id)" -eq "$chatId") {
                if ($m.text.Trim() -match '^(?:/people|المشاهدين|المتابعين)$') { Show-Viewers }
                elseif (-not $forwarded -and ((Get-Norm $m.text).Trim() -replace '\s+', ' ') -match '^(?:ابعت|ارسل|شارك|عيد|اعد)(?: (?:الطلب|طلب|الاعلان|اعلان))?(?: رقم)? (\d{1,6})$') { Send-Again $Matches[1] }
                else {
                    $reply = Read-Approval $book $m.text $m.from.id $chatId -Forwarded:$forwarded
                    if (-not $reply -and -not $forwarded) { Send-Alert "مفهمتش الرسالة دي. تقدر تكتب:`n• موافق 3`n• ارفض 3`n• عدّل 3 إلى 1700`n• المشاهدين`n• ابعت 3 (يوصل الإعلان للمشاهدين)`n`nعشان تضيف شخص: ابعتلي جهة اتصاله من تليجرام (📎 ثم جهة اتصال)، أو خليه يفتح البوت ويبعت أي رسالة." }
                }
            }
        }
        Write-Host "message received from: $kind"   # the log is public: no names, numbers or text
        if ($reply) {
            $n = $reply.Number; $item = $book[$n]
            switch -Regex ($reply.Action) {
                '^approved$' {
                    $text = Get-ApprovedMessage $book $n
                    Save-State
                    $buttons = @(@{ text = 'افتح الإعلان'; url = "https://haraj.com.sa/$($item.id)/" })
                    if ($text.Length -le 256) { $buttons = @(@{ text = 'انسخ الرسالة'; copy_text = @{ text = $text } }) + $buttons }
                    try {
                        Send-Alert "✅ رسالة $n معتمدة. انسخها وابعتها من رسائل حراج:"
                        Send-Alert $text $buttons
                    } catch { $item.status = 'pending'; $item.approved = $null; Save-State; throw }   # not delivered: you can approve again
                }
                '^changed$' { Save-State; Send-Alert "✏️ رسالة $n بعد التعديل، في انتظار موافقتك:`n`n$($item.message)" (Get-AskButtons $n $item) }
                '^rejected$' { Save-State; Send-Alert "🚫 رسالة $n اتلغت." }
                '^missing$' { Send-Alert "مفيش إعلان برقم $n." }
                '^already-released$' { Send-Alert "رسالة $n طلعتلك قبل كده. لو عاوز سعر تاني رد بـ: عدّل $n إلى (السعر)" }
                '^already-rejected$' { Send-Alert "رسالة $n كانت ملغية. لو رجعت في رأيك رد بـ: عدّل $n إلى (السعر)" }
            }
        }
    }
    if ($updates.Count) { Save-State -Urgent }
}

if ($Listen -gt 0) {
    $until = (Get-Date).AddSeconds($Listen)
    while (($left = [int]($until - (Get-Date)).TotalSeconds) -gt 0) {
        try { Read-Replies ([Math]::Min(40, $left)) } catch { Write-Warning $_.Exception.Message; Start-Sleep -Seconds ([Math]::Min(15, $left)) }
    }
    return
}

# ---------- photos ----------
# Reads the photos of one ad. Works only on Windows; any problem just leaves the ad to its text.
function Get-AdPhotos($Id) {
    $page = (Invoke-WebRequest "https://haraj.com.sa/$Id/" -UserAgent 'Mozilla/5.0' -UseBasicParsing -TimeoutSec 20).Content
    $urls = @([regex]::Matches($page, 'https://mimg[a-z0-9\-]*\.haraj\.com\.sa/userfiles\d*/[A-Za-z0-9_\-./]+?\.(?:jpe?g|png|webp)(?![A-Za-z0-9.\-])') | ForEach-Object { $_.Value } | Select-Object -Unique -First 6)
    if (-not $urls.Count) { return }
    $json = powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'read-photos.ps1') -Urls ($urls -join ' ') -Seconds 25
    if ($LASTEXITCODE -ne 0) { throw 'The photo reader stopped.' }
    foreach ($entry in (("$json") | ConvertFrom-Json)) { $entry }
}

# ---------- new ads ----------
$ads = @()
$problems = @()
# A search page holds only about 20 ads, and many sellers never write "laptop". So each check reads the main words,
# then the next few words in the whole country (all of them come round in about 3 minutes), then one word in each of
# your cities, which catches what the busy country pages push out. CHECK_NUMBER picks the words.
$searches = @($config.everyCheck | ForEach-Object { @{ term = $_; city = '' } })
$words = @($config.words)
if ($words.Count) {
    $turn = [int]$env:CHECK_NUMBER
    $others = @($words | Where-Object { @($config.everyCheck) -notcontains $_ })
    $each = [int]$config.wordsEachCheck
    for ($k = 0; $k -lt [Math]::Min($each, $others.Count); $k++) { $searches += @{ term = $others[($turn * $each + $k) % $others.Count]; city = '' } }
    foreach ($city in $cities) { $searches += @{ term = $words[$turn % $words.Count]; city = $city } }
}
foreach ($one in $searches) {
    try { $ads += @(Get-HarajAds $one.term $one.city) } catch { $problems += "$($one.term) $($one.city): $($_.Exception.Message)" }
}
$problems | ForEach-Object { Write-Warning $_ }
$ads = @($ads | Sort-Object Id -Unique)
if (-not $ads.Count) { throw 'No ads could be read from Haraj.' }

$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
# An old ad that was only renewed is not a new laptop. Old ads are not remembered, so they cannot push newer ones
# out of the memory; and an ad that already has a number is never sent again.
$numbered = @($book.Values | ForEach-Object { "$($_.id)" })
$new = @($ads | Where-Object { -not ($_.Posted -and $now - $_.Posted -gt 86400 * $config.maxAgeDays) -and -not $seen.Contains($_.Id) -and $numbered -notcontains $_.Id } | Sort-Object Posted -Descending)   # the newest first
$sent = 0; $wanted = @(); $unsure = @(); $left = @(); $looked = 0; $helped = 0; $texts = 0
foreach ($ad in $new) {
    $inCity = -not $cities.Count -or $cities -contains (Get-PlainText $ad.City)
    if ($firstRun -or -not $inCity) { $seen.Add($ad.Id); continue }
    $specs = Get-LaptopSpecs $ad
    if ($config.skipMac -and $specs.Mac) { $seen.Add($ad.Id); continue }   # no Macs at all
    if (Test-NeedsPhotos $specs) {
        if ($looked -ge 4) { continue }   # photos take time: the rest wait for the next check
        $looked++
        try {
            $ad | Add-Member Photos @(Get-AdPhotos $ad.Id) -Force
            $texts += @($ad.Photos).Count
            if (@((Get-LaptopSpecs $ad).FromPhoto).Count) { $helped++ }
        } catch { Write-Warning "photos not read: $($_.Exception.Message)" }
    }
    $r = Get-AdResult $ad $rules
    # Laptops inside the specs are sent. One whose ad does not say enough is sent too, after them and with a warning.
    $inside = $r.Verdict -eq 'هاته' -and $r.Cpu -notmatch 'غير مذكور'
    if ($inside) { $wanted += $r }
    elseif ($config.sendIncomplete -and (Test-Incomplete (Get-LaptopSpecs $ad) $r)) {
        $missing = @($r.Ask | Where-Object { $_ -ne 'السعر' })
        $r.Verdict = 'راجع'
        $r | Add-Member Warning "⚠️ المواصفات ناقصة$(if ($missing.Count) { ": $($missing -join ' و')" })"
        $unsure += $r
    } else { $left += $r; $seen.Add($ad.Id) }
}
try {
    if ($firstRun) { Send-Alert "✅ فلتر اللابتوبات اشتغل. هبعتلك الإعلانات الجديدة بس.`n📍 $(@($config.cities) -join '، ')" }
    foreach ($r in @($wanted) + @($unsure)) {
        $item = @{ id = $r.Id; name = $r.Name; message = $r.Message; status = 'pending'; approved = $null }
        $item.card = Get-ViewerCard $r   # without the age, which changes
        Send-Alert (Format-Result $r $next $(if ($r.Posted) { Get-Age $r.Posted })) (Get-AskButtons $next $item)
        $book["$next"] = $item
        $next++; $sent++
        $seen.Add($r.Id)   # only after a successful send, so a failure is retried
        $null = Send-ToViewers (Get-ViewerCard $r $(if ($r.Posted) { Get-Age $r.Posted })) @(@{ text = 'افتح الإعلان'; url = $r.Url })
    }
    if ($wanted.Count -and $left.Count) {
        $top = @($left | Group-Object Why | Sort-Object Count -Descending)[0].Name
        Send-Alert "استبعدت كمان $($left.Count) إعلان. أهم سبب: $top."
    }
} finally {
    if ($new.Count) { Save-State -Urgent:($sent -gt 0 -or $firstRun) }   # only when something changed, so GitHub gets no empty commits
}
Write-Output "ads read: $($ads.Count), new: $($new.Count), sent: $sent, incomplete: $($unsure.Count), excluded: $($left.Count), photos of ads read: $looked, texts found: $texts, useful: $helped, first run: $firstRun"