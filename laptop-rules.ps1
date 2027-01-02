# Decides on a Haraj laptop ad from its specs, works out the offer, and prepares the seller's message.
# Nothing here contacts a seller: this project has no code that can write to Haraj.
# Prices come from laptop-rules.json ($Rules). Price never changes a decision.

# Lower case, Western digits, one spelling for alef / teh marbuta / final yeh, no diacritics.
function Get-Norm($s) {
    $t = [Net.WebUtility]::HtmlDecode([Net.WebUtility]::HtmlDecode("$s")).ToLowerInvariant() -replace '[\u064B-\u0652\u0640\u200E\u200F]', '' -replace '[أإآ]', 'ا' -replace 'ة', 'ه' -replace 'ى', 'ي'
    for ($d = 0; $d -le 9; $d++) { $t = $t.Replace([string][char](0x0660 + $d), "$d").Replace([string][char](0x06F0 + $d), "$d") }
    $t
}

$script:Ordinals = [ordered]@{ 'حادي عشر' = 11; '(?:ث|ت)اني عشر' = 12; '(?:ث|ت)ال(?:ث|ت) عشر' = 13; 'رابع عشر' = 14; 'عاشر' = 10; 'تاسع' = 9; '(?:ث|ت)امن' = 8; 'سابع' = 7; 'سادس' = 6; 'خامس' = 5 }
$script:Cards = 2050, 2060, 2070, 2080, 3050, 3060, 3070, 3080, 4050, 4060, 4070, 4080, 4090, 5050, 5060, 5070, 5080, 5090
$script:MacWords = 'mac ?book|ما[كب] ?بو?ك|(?<![\u0621-\u064A])(?:ال)?ماك(?![\u0621-\u064A])|(?<![a-z])mac(?![a-z])'
$script:LaptopWords = 'لابتوب|لاب توب|(?<![\u0621-\u064A])لاب(?![\u0621-\u064A])|laptop|notebook|نوت ?بوك|محمول|legion|ليجن|(?<![a-z])(?:rog|tuf|loq)(?![a-z])|nitro|نيترو|predator|omen|victus|katana|cyborg|zephyrus|alienware|ideapad|vivobook|zenbook|thinkpad|ثينك ?باد|matebook|elitebook|probook|latitude|inspiron|vostro|pavilion|thinkbook|yoga'

function Get-IntelGen($Model, $Suffix) {
    if ($Model.Length -eq 5 -or $Model[0] -eq '1') { return [int]$Model.Substring(0, 2) }   # 12700, 1165 (G7), 1235 (U)
    [int]$Model.Substring(0, 1)
}

# Every Intel Core / Ultra processor named in the text.
function Find-Cpus($t) {
    $found = @()
    foreach ($m in [regex]::Matches($t, '(?<![a-z0-9])(?:i|اي|اى)\s?-?\s?([3579])(?![0-9])(?:[\s\-_]*(?:intel\s*)?(\d{4,5})\s?(hx|hk|h|u|p|g[1-7])?(?![0-9]))?')) {
        $before = $t.Substring([Math]::Max(0, $m.Index - 14), $m.Index - [Math]::Max(0, $m.Index - 14))
        if ($before -match '(?:يعادل|مثل|بقوه|اقوي من|افضل من)\s*(?:ال)?(?:core|كور|معالج)?\s*$') { continue }   # "equal to an i5"
        $model = $m.Groups[2].Value
        $gen = $null
        if ($model) { $gen = Get-IntelGen $model; if ($gen -gt 14 -or $gen -lt 2) { $gen = $null; $model = '' } }
        $found += [pscustomobject]@{ Family = 'i' + $m.Groups[1].Value; Gen = $gen; Model = $(if ($model) { "$model$($m.Groups[3].Value)".ToUpper() }); At = $m.Index }
    }
    foreach ($m in [regex]::Matches($t, '(?:ultra|الترا)\s?-?\s?([579])(?![0-9])(?:[\s\-]*(\d{3})\s?(hx|h|u|v)?(?![0-9a-z]))?')) {
        $found += [pscustomobject]@{ Family = 'Ultra ' + $m.Groups[1].Value; Gen = $null; Model = "$($m.Groups[2].Value)$($m.Groups[3].Value)".ToUpper(); At = $m.Index }
    }
    if (-not $found.Count) {   # "13650HX" alone: the number itself gives the family and the generation
        foreach ($m in [regex]::Matches($t, '(?<![a-z0-9])(1[0-4])([3-9])(\d\d)\s?(hx|hk|h|u|p)(?![a-z0-9])')) {
            $family = switch ($m.Groups[2].Value) { '3' { 'i3' } '4' { 'i5' } '5' { 'i5' } '9' { 'i9' } default { 'i7' } }
            $found += [pscustomobject]@{ Family = $family; Gen = [int]$m.Groups[1].Value; Model = ($m.Value -replace '\s', '').ToUpper(); At = $m.Index }
        }
    }
    $found
}

# Generation written in words: "الجيل الثاني عشر", "جيل 12", "12th gen".
function Find-Gen($t) {
    foreach ($m in [regex]::Matches($t, '(?<![\u0621-\u064A])(?:ال)?جيل\s*(?:ال)?\s*(\d{1,2})(?![0-9])|(?<![0-9])(\d{1,2})\s?th(?![a-z])|(?<![0-9])(1[0-4])\s?gen(?![a-z])|(?<![a-z])gen(?:eration)?\s?(1[0-4])(?![0-9])')) {
        $n = [int](1..4 | ForEach-Object { $m.Groups[$_].Value } | Where-Object { $_ } | Select-Object -First 1)
        if ($n -ge 2 -and $n -le 14) { return $n }
    }
    foreach ($word in $script:Ordinals.Keys) { if ($t -match "(?<!(?:ssd|nvme|هارد)[^\n]{0,12})(?<![\u0621-\u064A])(?:ال)?جيل\s+(?:ال)?$word") { return $script:Ordinals[$word] } }
    $null
}

# RTX numbers in the text, without mistaking a price for a card.
function Find-Cards($t, $Price) {
    $all = @()
    foreach ($m in [regex]::Matches($t, '(?<![0-9])([2-5]0[5-9]0)(?![0-9])')) {
        $n = [int]$m.Value
        if ($script:Cards -notcontains $n) { continue }
        $before = $t.Substring([Math]::Max(0, $m.Index - 22), $m.Index - [Math]::Max(0, $m.Index - 22))
        $after = $t.Substring($m.Index + 4, [Math]::Min(10, $t.Length - $m.Index - 4))
        $named = $before -match '(?:rtx|nvidia|geforce|نفيديا|انفيديا|كرت|كارت|ار ?تي ?(?:اكس|اكسي))[^0-9]*$' -or $after -match '^\s?(?:ti|rtx|super|laptop)'
        $money = $n -eq $Price -or $after -match '^\s?(?:ريال|ر\.?س|sar|rs)' -or $before -match '(?:سعر\S*|حد\S*|سوم\S*|المطلوب|بـ?)\s*:?\s*$'
        if ($before -match '(?:اقل|اقوي|افضل|احسن|اسرع) من\s*(?:rtx|كرت|كارت)?\s*$|(?:يعادل|بدل|مثل)\s*(?:rtx|كرت|كارت)?\s*$') { continue }   # compared with another card
        if ($named -or -not $money) { $all += $n }
    }
    @($all | Select-Object -Unique)
}

# The Ryzen named in the text: its class (3, 5, 7, 9), model, and whether it is recent. Recent = 5000 series or
# newer, the years of Intel generation 11 and up. A 40 or 50 series RTX only came with recent ones.
function Find-Ryzen($t, $Card, $Price) {
    $class = $null; $model = $null
    foreach ($m in [regex]::Matches($t, '(?:ryzen|رايزن|ريزن|رايزين)\s*(?:tm|\(tm\))?\s*(?:ai\s*)?(?:max\+?\s*)?(?:([3579])(?![0-9]))?\s*(?:pro\s*)?(?:hx\s*)?[-\s]*(?:(\d{3,4})\s?(hs|hx|h|u|x3d)?(?![0-9a-z]))?')) {
        if (-not $class -and $m.Groups[1].Value) { $class = $m.Groups[1].Value }
        $n = $m.Groups[2].Value
        if (-not $n -or $model) { continue }
        if ($n.Length -eq 3) { if ($n -notmatch '^[1-4]\d0$|^3[679]5$') { continue } }
        elseif (-not $m.Groups[3].Value -and ($script:Cards -contains [int]$n -or [int]$n -eq $Price -or $n -match '^(?:1000|1024|20[0-2]\d)$')) { continue }
        $model = "$n$($m.Groups[3].Value)".ToUpper()
    }
    $recent = $(if ($model -match '^\d{4}') { [int]$model.Substring(0, 1) -ge 5 } elseif ($model) { $true } elseif ($Card -ge 4050) { $true })
    [pscustomobject]@{ Class = $class; Model = $model; Recent = $recent }
}

# What the photos say. $Photos is the list from read-photos.ps1. Numbers come first; the sticker's look is used only without them.
# The modern sticker is a solid blue square whose logo is read as "CORe"; the old one is read as "CORE" or has "inside".
function Read-Photos($Photos) {
    $o = [ordered]@{ Cpu = $null; Gen = $null; Sticker = $null; Ryzen = $null; Card = $null; Chip = $null }
    $texts = @($Photos | Where-Object { $_.text })
    if (-not $texts.Count) { return [pscustomobject]$o }
    $t = Get-Norm (@($texts | ForEach-Object { $_.text }) -join "`n")
    $cpus = @(Find-Cpus $t)
    $o.Cpu = @($cpus | Where-Object { $_.Gen })[0]
    if (-not $o.Cpu) { $o.Cpu = @($cpus | Where-Object { $_.Family -match 'Ultra' -and $_.Model })[0] }
    if ($t -match '(?<![0-9])(\d{1,2})th gen' -and [int]$Matches[1] -ge 4 -and [int]$Matches[1] -le 14) { $o.Gen = [int]$Matches[1] }
    $new = @($texts | Where-Object { $_.text -cmatch '[Cc][O0o]Re' -or ($_.kind -eq 'blue' -and $_.text -match 'c[o0]re') }).Count
    $old = @($texts | Where-Object { $_.text -match 'celeron|pentium' -or ($_.text -match 'inside' -and $_.text -match 'intel|core') }).Count
    if ($new -and -not $old) { $o.Sticker = 'new' } elseif ($old -and -not $new) { $o.Sticker = 'old' }
    if ($t -match 'ryzen') { $o.Ryzen = Find-Ryzen $t 0 0 }
    $cards = @([regex]::Matches($t, 'rtx\s?(\d{4})(?![0-9])') | ForEach-Object { [int]$_.Groups[1].Value } | Where-Object { $script:Cards -contains $_ } | Select-Object -Unique)
    if ($cards.Count -eq 1) { $o.Card = $cards[0] }
    if ($t -match 'apple m([1-5])\s*(pro|max|ultra)?(?![a-z])') { $o.Chip = ("M$($Matches[1]) " + (Get-Culture).TextInfo.ToTitleCase("$($Matches[2])")).Trim() }
    [pscustomobject]$o
}

# True when the text leaves out something that the photos may show.
function Test-NeedsPhotos($s) {
    if ($s.Skip -or $s.Many -or ($s.Gen -and $s.Gen -le 10) -or $s.RyzenRecent -eq $false) { return $false }
    if ($s.Mac) { return -not $s.Chip }
    if ($s.Amd) { return $null -eq $s.RyzenRecent -or $s.CardKind -eq 'unknown' }
    (-not $s.Gen -and $s.Family -notmatch 'Ultra') -or $s.CardKind -eq 'unknown'
}

function Get-LaptopSpecs($Ad) {
    $title = Get-Norm $Ad.Title
    $body = ((Get-Norm $Ad.Text) -split 'كلمات (?:مفتاحي|دلالي|بحث)|keywords|tags\s*:')[0]   # drop keyword stuffing
    $t = "$title `n $body"
    $s = [ordered]@{ Title = $title; All = $t; Skip = $null; Mac = $false; Chip = $null; MacNote = $null; Family = $null; Gen = $null; Model = $null
        Card = $null; CardKind = 'unknown'; Amd = $false; Many = $false; State = 'غير مذكور'; Ram = $null; Disk = $null; Price = 0; Talk = 'غير مذكور'; Broken = $false
        Sticker = $null; FromPhoto = @(); RyzenClass = $null; RyzenModel = $null; RyzenRecent = $null }

    # --- asking price (1, 5, 100 are placeholders on Haraj) ---
    if ($Ad.Price -ge 300) { $s.Price = [int]$Ad.Price }
    else {
        $p = [regex]::Match($t, '(?:السعر|سعره|سعرها|المطلوب|حدي|الحد)\s*(?:هو|فيه|فيها|النهائي|نهائي)?\s*[:=]?\s*(\d{1,2}[,.]?\d{3}|\d{3})(?![0-9])')
        if ($p.Success) { $v = [int]($p.Groups[1].Value -replace '[,.]', ''); if ($v -ge 300) { $s.Price = $v } }
    }
    if ($t -match '(?:غير|ليس|مو|مب|مش) قابل لل(?:تفاوض|نقاش)|(?:سعر\S*|الحد|حدي?)[^\n]{0,15}نهائي|\d\s*(?:ريال)?[\s()\-–]*نهائي|السعر ثابت|سعر ثابت|بدون (?:مفاصل|تفاوض|نقاش)|لا يوجد تفاوض|اخر سعر') { $s.Talk = 'السعر نهائي' }
    elseif ($t -match '(?<![\u0621-\u064A])(?:ع|عل|علي )?(?:ال)?سوم(?![\u0621-\u064A])') { $s.Talk = 'على السوم' }
    elseif ($t -match 'قابل للتفاوض|للتفاوض|قابل للنقاش|نتفاهم|negotiable') { $s.Talk = 'قابل للتفاوض' }

    # --- new or used ---
    $c = $t -replace '(?:بطاري\S*|شاحن\S*|شاش\S*|هارد\S*|رام\S*|كيبورد\S*|ويندوز|قطع\S*|ssd|battery)\s+(?:ال)?(?:جديد\S*|new)', ' ' -replace 'سعر\S*\s+(?:وهو\s+|في\s+)?(?:ال)?جديد\S*', ' ' -replace '(?:اشتري|شري)\S*\s+(?:وهو\s+)?جديد\S*', ' '
    $unused = '(?:غير|لم|ما|مو|مب|بدون)\s+(?:ي|ت)?(?:مستخدم|مستعمل|ستخدم|ستعمل|استخدام|استعمال|انفتح|نفتح|فتح)\S*'
    $c = $c -replace '(?:مبلغ|ضمان)\s+(?:ال)?جديد\S*|(?:ال)?جديد\S*\s+(?:منه\s+)?بـ?\s?\d+|(?:لل|سهل\S* ال|سهول\S* ال)استخدام\S*|(?:لم|ما)\s+(?:يتم\s+)?(?:ي)?(?:ستخدم|ستعمل|فتح)\S*\s+(?:ل|او\s|من قبل|للصيان)\S*', ' '
    $isNew = $c -match $unused
    $c = $c -replace $unused, ' '
    if ($c -match 'مستعمل|مستخدم|استخدام|استعمال|استخدمت|استعملت|نظيف|شبه (?:ال)?جديد|(?:زي|مثل|كان[هو]|ك|اخو|بحاله) ?(?:ال)?جديد|(?<![a-z])used(?![a-z])|like new') { $isNew = $false; $s.State = 'مستعمل' }
    elseif ($c -match '(?<![\u0621-\u064A])(?:ال)?جديد[هة]?(?![\u0621-\u064A])|بالكرتون|في الكرتون|متبرشم|مبرشم|مغلف|(?<![a-z])(?:brand new|new|sealed)(?![a-z])') { $isNew = $true }
    if ($isNew) { $s.State = 'جديد' }
    $s.Broken = $t -match '(?<![\u0621-\u064A])(?:خربان|عطلان|لا يعمل|ما ?يشتغل|ما ?يفتح|مكسور|يحتاج صيانه|قطع غيار)'

    # --- what it is ---
    $cpus = @(Find-Cpus $t)
    $s.Mac = $t -match $script:MacWords -and -not ($title -match $script:LaptopWords -and $title -notmatch $script:MacWords)
    $part = '^\W*(?:للبيع\s+)?(?:شاحن|شواحن|شاش[هة]|شاشات|بطاري|كيبورد|لوحه مفاتيح|حقيب|شنط|هارد|رام(?:ات)?(?![\u0621-\u064A])|كيبل|كابل|سلك|وصله|قطع|حامل|ستاند|قاعده|مبرد|ماوس|مذربورد|ماذربورد|motherboard|charger|battery|monitor|كرت شاش|كارت شاش)'
    if ($title -match '^\W*(?:مطلوب|احتاج|محتاج|ابحث|نبحث|ابغ[اي]|ابي|نشتري|اشتري|شراء|wanted)') { $s.Skip = 'مطلوب شراء' }
    elseif ($t -match '(?<![\u0621-\u064A])(?:تم البيع|تم بيع|مباع|انباع)(?![\u0621-\u064A])') { $s.Skip = 'تم البيع' }
    elseif ($title -match $part -or ($title -replace '(?:ما|لم|بدون|من غير|مو|غير)\s?(?:\S+\s+){0,2}صيانه', ' ') -match 'صيانه|اصلاح|تصليح|تاجير|للايجار|فرمته|تنزيل برامج') { $s.Skip = 'قطعة أو خدمة، مش لابتوب' }
    elseif ($t -match 'i ?mac|ايماك|اي ماك|mac ?mini|ماك ميني|mac ?studio' -and $t -notmatch 'mac ?book|ماك ?بوك') { $s.Skip = 'مش لابتوب' }
    elseif ($title -match 'idea ?cent(?:re|er)|all[ -]?in[ -]?one|الكل في واحد' -or ($title -notmatch $script:LaptopWords -and $t -match 'idea ?cent(?:re|er)|all[ -]?in[ -]?one|الكل في واحد')) { $s.Skip = 'مش لابتوب' }
    elseif (-not $s.Mac -and $title -notmatch $script:LaptopWords -and ($t -match '(?<![a-z])pc(?![a-z])|بي ?سي|كيس|تجميع|مكتبي|desktop|مبرد مائي|باور ?سبلاي' -or $t -notmatch $script:LaptopWords)) {
        if (-not ($cpus | Where-Object { $_.Model -match '[HUPXV]$|G\d$' }) -or $t -match 'تجميع|مكتبي|desktop') { $s.Skip = 'مش لابتوب' }
    }

    # --- processor ---
    if ($s.Mac) {
        $chips = @([regex]::Matches($t, '(?<![a-z0-9\u0621-\u064A])(?:m|ام|إم)\s?-?([1-5])(?![0-9])\s*(pro|max|ultra|برو|ماكس|الترا)?(?![a-z])') | ForEach-Object {
            $kind = switch -Regex ($_.Groups[2].Value) { '^(?:pro|برو)$' { ' Pro' } '^(?:max|ماكس)$' { ' Max' } '^(?:ultra|الترا)$' { ' Ultra' } default { '' } }
            'M' + $_.Groups[1].Value + $kind } | Select-Object -Unique)
        if ($chips.Count) {
            $s.Chip = @($chips | Sort-Object Length -Descending)[0]   # "M1 ... M1 Pro" names one machine
            $s.Many = @($chips | ForEach-Object { $_.Substring(0, 2) } | Select-Object -Unique).Count -gt 1
        }
        elseif ($t -match '(?<![a-z0-9])a18|mac ?book neo') { $s.Chip = 'Neo' }
        elseif ($cpus.Count -or $t -match '(?<![a-z])intel(?![a-z])|انتل|(?:core|كور)\s?[3579](?![0-9])') { $s.Chip = 'Intel'; if ($cpus.Count) { $s.Family = $cpus[0].Family } }
        elseif ($t -match '(?<![a-z])neo(?![a-z])|(?<![a-z0-9])a18') { $s.Chip = 'Neo' }
        elseif ($t -match "(?:ماك ?بو?ك|ماك|mac ?book|mac)\s+(?:اير\s+|برو\s+)?(?:نيو|new)(?![a-z\u0621-\u064A])") {
            $s.MacNote = 'اتأكد: Neo ولا جديد؟'
            if ($Matches[0] -match 'نيو') { $s.Chip = 'Neo' }
            if ($c -notmatch '(?<![\u0621-\u064A])جديد' ) { $s.State = $(if ($s.State -eq 'جديد') { 'غير مذكور' } else { $s.State }) }
        }
        $s.CardKind = 'builtin'
    } else {
        $inTitle = @($cpus | Where-Object { $_.At -lt $title.Length })
        $main = $(if ($inTitle.Count) { $inTitle[0] } elseif ($cpus.Count) { $cpus[0] })
        if ($main) {
            $full = @($cpus | Where-Object { $_.Family -eq $main.Family -and $_.Model })
            if (-not $main.Model -and $full.Count) { $main = $full[0] }
            $s.Family = $main.Family; $s.Gen = $main.Gen; $s.Model = $main.Model
            $s.Many = @($cpus | Where-Object { $_.Model } | ForEach-Object { "$($_.Family) $($_.Gen)" } | Select-Object -Unique).Count -gt 1 -or @($cpus | ForEach-Object Family | Select-Object -Unique).Count -gt 1
        }
        if (-not $s.Gen -and $s.Family -notmatch 'Ultra') { $s.Gen = Find-Gen $t }
        $s.Amd = -not $cpus.Count -and $t -match 'ryzen|رايزن|ريزن|رايزين|(?<![a-z])amd(?![a-z])'

        # --- graphics card ---
        $cards = @(Find-Cards $t $s.Price)
        if ($cards.Count) { $s.Card = $cards[0]; $s.CardKind = 'rtx'; if ($cards.Count -gt 1) { $s.Many = $true } }
        elseif ($t -match '(?<![a-z])(gtx\s?\d{3,4}|mx\s?\d{3}|quadro(?:\s\w+)?|rtx\s?a?\d{3,4}|radeon\s?rx\s?\d+\w*|rx\s?\d{4}\w*|arc\s?a\d{3}|t[45612]\d{2,3}(?= ?(?:gb|gpu|nvidia)))') { $s.Card = $Matches[1].ToUpper(); $s.CardKind = 'other' }
        elseif ($t -match '(?<![a-z])rtx|geforce|nvidia|نفيديا') { $s.CardKind = 'unknown' }   # a card without its number
        elseif ($t -match 'iris|(?<![a-z])uhd|hd graphics|intel(?:\(r\))? graphics|intel(?:\(r\))? arc|(?<![a-z])arc graphics|مدمج|(?:كرت|كارت)[^\n]{0,12}(?:داخلي|مشترك)|integrated|(?:بدون|من غير) (?:كرت|كارت)') { $s.CardKind = 'builtin' }
    }

    # --- RAM and storage (shown only) ---
    $r = $t -replace '(?:lp|g)?ddr\s?\d?x?', ' '
    $sizes = 4, 6, 8, 12, 16, 18, 20, 24, 32, 36, 40, 48, 64, 96, 128
    foreach ($p in '(?:(?<![\u0621-\u064A])(?:وال|ال|و|ب)?(?:رامات|رام)(?![\u0621-\u064A])|(?<![a-z])ram|ذاكره عشوائيه|memory)[^0-9\n]{0,25}(\d{1,3})(?![0-9])', '(?<![0-9])(\d{1,3})\s*(?:gb|g|جيجا\S*|جيقا|قيقا|جيغا)?\s*(?:(?<![\u0621-\u064A])(?:وال|ال|و|ب)?(?:رامات|رام)(?![\u0621-\u064A])|(?:of )?ram(?![a-z]))') {
        foreach ($m in [regex]::Matches($r, $p)) { if (-not $s.Ram -and $sizes -contains [int]$m.Groups[1].Value) { $s.Ram = $m.Groups[1].Value + 'GB' } }
    }
    $m = [regex]::Match($r, '(?<![0-9])(128|256|500|512|1000|1024)\s*(?:gb|g|جيجا\S*|جيقا|قيقا|جيغا|ssd|nvme|هارد)|(?:ssd|nvme|هارد\S*|تخزين\S*|مساح\S*|storage)[^0-9\n]{0,15}(128|256|500|512|1000|1024)(?![0-9])|(?<![0-9])([1-4])\s*(?:tb|tera|تيرا|تيرابايت|t(?![a-z]))')
    if ($m.Success) { $s.Disk = $(if ($m.Groups[3].Value) { $m.Groups[3].Value + 'TB' } else { $m.Groups[1].Value + $m.Groups[2].Value + 'GB' }) }
    elseif ($r -match '(?:واحد|1)?\s*(?:تيرا|(?<![a-z])tera)(?![a-z])') { $s.Disk = '1TB' }
    # --- Ryzen, then whatever only the photos show (what is written in the ad always wins) ---
    if ($s.Amd) { $z = Find-Ryzen $t $s.Card $s.Price; $s.RyzenClass = $z.Class; $s.RyzenModel = $z.Model; $s.RyzenRecent = $z.Recent }
    # Intel gives the Evo name only to generation 11 and later (Samsung also sells an "EVO" disk).
    if (-not $s.Mac -and -not $s.Amd -and -not $s.Gen -and $s.Family -match '^i[579]$' -and $t -match '(?<![a-z])(?<!(?:samsung|سامسونج|\d{3})\s?)evo(?![a-z])(?!\s?(?:plus|ssd))') { $s.Sticker = 'new' }
    if ($Ad.Photos) {
        $f = Read-Photos $Ad.Photos
        if ($s.Mac) { if (-not $s.Chip -and $f.Chip) { $s.Chip = $f.Chip; $s.FromPhoto += 'المعالج' } }
        else {
            if (-not $s.Family -and -not $s.Gen -and -not $s.Amd -and $f.Ryzen -and -not $f.Cpu) { $s.Amd = $true }
            if ($s.Amd) {
                if ($f.Ryzen.Model -and -not $s.RyzenModel -and (-not $s.RyzenClass -or $s.RyzenClass -eq $f.Ryzen.Class)) { $s.RyzenClass = $f.Ryzen.Class; $s.RyzenModel = $f.Ryzen.Model; $s.RyzenRecent = $f.Ryzen.Recent; $s.FromPhoto += 'المعالج' }
            } elseif (-not $s.Gen -and $s.Family -notmatch 'Ultra') {
                if ($f.Cpu -and (-not $s.Family -or $s.Family -eq $f.Cpu.Family)) { $s.Family = $f.Cpu.Family; $s.Gen = $f.Cpu.Gen; $s.Model = $f.Cpu.Model; $s.FromPhoto += 'المعالج' }
                elseif (-not $f.Cpu -and $f.Gen) { $s.Gen = $f.Gen; $s.FromPhoto += 'الجيل' }
                elseif (-not $f.Cpu -and $f.Sticker) { $s.Sticker = $f.Sticker; $s.FromPhoto += 'الاستيكر' }
            }
            if ($s.CardKind -eq 'unknown' -and $f.Card) { $s.Card = $f.Card; $s.CardKind = 'rtx'; $s.FromPhoto += 'الكارت' }
            if ($s.Amd -and $null -eq $s.RyzenRecent -and $s.Card -ge 4050) { $s.RyzenRecent = $true }
        }
    }
    [pscustomobject]$s
}

function New-Decision($Verdict, $Why, $Range, $Ask) { [pscustomobject]@{ Verdict = $Verdict; Why = $Why; Range = $Range; Ask = @($Ask | Where-Object { $_ }) } }

# A Ryzen is priced like the Intel of the same class (Ryzen 5 = i5, 7 = i7, 9 = i9), as you approved. When that class
# has several prices for one card, the lowest row is used. Returns nothing when your table has no price.
function Get-RyzenRange($s, $Rules) {
    if (-not $s.RyzenClass) { return }
    $family = "i$($s.RyzenClass)"
    if ($s.CardKind -eq 'rtx') {
        foreach ($row in $Rules.withCard) { if ($row.cpu -contains $family -and $row.cards."$($s.Card)") { return , $row.cards."$($s.Card)" } }
    } elseif ($s.CardKind -eq 'builtin' -and $Rules.noCard.$family) {
        return , $(if ($s.State -eq 'جديد') { $Rules.noCard.$family.new } else { $Rules.noCard.$family.used })
    }
}

# The first rule that fits is the decision. Price is never looked at here.
function Get-Decision($s, $Rules) {
    if ($s.Skip) { return New-Decision 'استبعد' $s.Skip }
    if ($s.Mac) {
        if ($s.Chip -eq 'Intel') { return New-Decision 'استبعد' 'ماك بمعالج إنتل' }
        if ($s.Many) { return New-Decision 'راجع' 'الإعلان فيه أكتر من جهاز' }
        if ($s.Chip -match 'Max|Ultra') { return New-Decision 'راجع' "معالج $($s.Chip)" }
        if ($s.State -eq 'جديد') { return New-Decision 'راجع' 'ماك جديد' $null $(if (-not $s.Chip) { 'المعالج' }) }
        if ($s.Chip) { return New-Decision 'هاته' "ماك $($s.Chip)" $Rules.mac.($s.Chip) }
        # No chip in the ad. Macs up to 2019 are all Intel, and MacBook Pros from 2021 on are all M.
        $year = $(if ($s.Title -match '(?<![0-9])(20[012]\d)(?![0-9])') { [int]$Matches[1] } elseif ($s.All -match '(?:mac ?book|ماك ?بو?ك)[^\n]{0,20}?(?<![0-9])(20[012]\d)(?![0-9])|(?:موديل|سنه|اصدار)\s*(20[012]\d)(?![0-9])') { [int]("$($Matches[1])$($Matches[2])") })
        if ($year -and $year -le 2019) { return New-Decision 'استبعد' "ماك $year، يعني معالج إنتل" }
        $pro = $s.Title -match '(?<![a-z])pro(?![a-z])|(?<![\u0621-\u064A])برو(?![\u0621-\u064A])' -or $s.All -match 'mac ?book\s*pro(?![a-z])|ماك ?بو?ك\s*برو(?![\u0621-\u064A])'
        if ($pro -and $year -lt 2021) { return New-Decision 'استبعد' 'ماك برو من غير معالج M' }
        return New-Decision 'راجع' 'اسأل عن المعالج' $null 'المعالج'
    }
    $ultra = $s.Family -match 'Ultra'
    $modern = $ultra -or ($s.Family -and $s.Gen -ge 11)
    if ($s.Many) { return New-Decision 'راجع' 'الإعلان فيه أكتر من جهاز' }
    if (-not $ultra -and -not $s.Amd -and $s.Gen -and $s.Gen -le 10) { return New-Decision 'استبعد' "معالج جيل $($s.Gen)" }
    # Rules 2 and 6: the sticker, as read from the photos.
    $byStickerOnly = $s.Sticker -and -not $ultra -and -not $s.Amd -and -not $s.Gen
    if ($byStickerOnly -and $s.Sticker -eq 'old') { return New-Decision 'استبعد' 'استيكر إنتل قديم' }
    if ($s.Amd -and $s.RyzenRecent -eq $false) { return New-Decision 'استبعد' "رايزن قديم ($($s.RyzenModel))" }
    if ($s.CardKind -eq 'rtx' -and 4080, 4090, 5080, 5090 -contains $s.Card) { return New-Decision 'راجع' 'كارت من الفئة الغالية' }
    if ($byStickerOnly -and $s.CardKind -ne 'other') { return New-Decision 'هاته' 'استيكر حديث' $null $(@('موديل المعالج') + @(if ($s.CardKind -eq 'unknown') { 'كارت الشاشة' })) }
    if ($s.Amd -and $s.RyzenRecent -and $s.CardKind -ne 'other') {
        $range = Get-RyzenRange $s $Rules
        return New-Decision 'هاته' "رايزن$(if ($range) { " بسعر i$($s.RyzenClass)" })" $range $(if ($s.CardKind -eq 'unknown') { 'كارت الشاشة' })
    }
    if ($modern -and $s.CardKind -eq 'rtx') {
        foreach ($row in $Rules.withCard) {
            if ((($row.cpu -contains $s.Family) -and ($row.gens -contains $s.Gen)) -or ($row.orCpu -and $row.orCpu -eq $s.Family)) {
                $range = $row.cards."$($s.Card)"
                if ($range) { return New-Decision 'هاته' 'مطابق للقائمة' $range }
            }
        }
        return New-Decision 'راجع' "كارت $($s.Card) مش في قائمة المعالج ده"
    }
    if ($modern -and $s.CardKind -eq 'builtin') {
        $group = $Rules.noCard.($s.Family)
        return New-Decision 'هاته' 'من غير كارت خارجي' $(if ($group) { if ($s.State -eq 'جديد') { $group.new } else { $group.used } })
    }
    if ($modern -and $s.CardKind -eq 'unknown') { return New-Decision 'هاته' 'اسأل عن الكارت' $null 'كارت الشاشة' }
    if (-not $s.Family -and -not $s.Amd -and -not $s.Gen -and $s.CardKind -eq 'unknown' -and $s.State -eq 'جديد') { return New-Decision 'هاته' 'اسأل عن المعالج والكارت' $null @('المعالج', 'كارت الشاشة') }
    $ask = @()
    if (-not $s.Amd -and (-not $s.Family -or -not $s.Gen)) { $ask += $(if ($s.Family) { 'موديل المعالج' } else { 'المعالج' }) }
    if ($s.CardKind -eq 'unknown') { $ask += 'كارت الشاشة' }
    $why = $(if ($s.Amd) { 'معالج AMD' } elseif ($s.CardKind -eq 'other') { "كارت $($s.Card) مش في القائمة" } else { 'معلومات ناقصة' })
    New-Decision 'راجع' $why $null $ask
}

# Section 7. Returns $null when there is no price of yours to use.
function Get-Offer($s, $Range) {
    if (-not $Range) { return $null }
    $start = $Range[0]; $max = [int]$Range[1]; $price = $s.Price; $notes = @()
    if ($null -ne $start -and $price -and $price -le $start) { $offer = $price; if ($price -lt $start) { $notes += 'افحص الجهاز كويس' } }
    elseif ($price -and $s.Talk -eq 'السعر نهائي' -and $price -le $max) { $offer = $price }
    elseif ($null -eq $start) { $offer = $(if ($price) { [Math]::Min($price, $max) } else { $max }) }
    else { $offer = [int]$start }
    if ($price -gt $max) { $notes += "أعلى من حدّي بـ $($price - $max)" }
    [pscustomobject]@{ Offer = [int]$offer; Max = $max; Notes = $notes }
}

function Get-SellerMessage($Name, $Offer, $Ask) {
    if ($Offer -and -not @($Ask).Count) { return "السلام عليكم، بخصوص إعلان $Name، هل هو متاح؟ أقدر آخذه بـ $Offer ريال بعد الفحص. إذا يناسبك نتفق على موعد الاستلام." }
    if (@($Ask).Count) { return "السلام عليكم، بخصوص إعلان $Name، هل هو متاح؟ ممكن تذكر لي $(@($Ask) -join ' و')؟ وشكرًا." }
    "السلام عليكم، بخصوص إعلان $Name، هل هو متاح؟ وشكرًا."
}

# Everything about one ad. Number is the one you reply with.
function Get-AdResult($Ad, $Rules) {
    $s = Get-LaptopSpecs $Ad
    $d = Get-Decision $s $Rules
    $offer = $(if ($d.Verdict -eq 'هاته') { Get-Offer $s $d.Range })
    $ask = @($d.Ask)
    if (-not $offer -and -not $s.Price) { $ask += 'السعر' }
    $notes = @($d.Why) + @($s.MacNote) + @($offer.Notes)
    if (@($s.FromPhoto).Count) { $notes += "$(@($s.FromPhoto) -join ' و') من الصورة بقراءة آلية، اتأكد بعينك" }
    if ($d.Verdict -eq 'راجع' -and -not $s.Mac -and -not $s.Amd -and -not $s.Gen -and $s.Family -notmatch 'Ultra') { $notes += 'بص على الاستيكر في الصورة: دايرة بيضاوية = استبعد، مربع أزرق = هاته' }
    if ($s.Broken) { $notes += 'الإعلان يذكر عطل' }
    $name = ("$($Ad.Title)" -replace '[\s]+', ' ').Trim(); if ($name.Length -gt 60) { $name = $name.Substring(0, 60).Trim() + '…' }
    $cpu = 'غير مذكور'
    if ($s.Mac) { if ($s.Chip) { $cpu = $s.Chip } }
    elseif ($s.Family) { $cpu = $s.Family + $(if ($s.Model) { $(if ($s.Family -match 'Ultra') { ' ' } else { '-' }) + $s.Model }) + $(if ($s.Gen) { " (جيل $($s.Gen))" } elseif ($s.Family -notmatch 'Ultra') { ' (الجيل غير مذكور)' }) }
    elseif ($s.Amd) { $cpu = $(if ($s.RyzenClass -or $s.RyzenModel) { "Ryzen $($s.RyzenClass) $($s.RyzenModel)" -replace '\s+', ' ' } else { 'AMD' }) } elseif ($s.All -match '(?<![a-z])core\s?([3579])(?![0-9])(?:\s(\d{3}[a-z]{1,2}))?') { $cpu = ("Core $($Matches[1]) $($Matches[2])").Trim().ToUpper() } elseif ($s.Gen) { $cpu = "غير مذكور (جيل $($s.Gen))" }
    if ($s.Sticker -eq 'new' -and -not $s.Gen) { $cpu = "$(if ($s.Family) { $s.Family } elseif ($cpu -match '^Core') { $cpu } else { 'إنتل' }) (استيكر حديث، جيل 11 أو أحدث)" }
    $card = switch ($s.CardKind) { 'rtx' { "RTX $($s.Card)" } 'other' { "$($s.Card)" } 'builtin' { 'مدمج' } default { 'غير مذكور' } }
    [pscustomobject]@{
        Id = $Ad.Id; Verdict = $d.Verdict; Why = $d.Why; Name = $name; State = $s.State; Cpu = $cpu; Card = $card; Ram = $s.Ram; Disk = $s.Disk
        City = "$($Ad.City)"; Posted = $Ad.Posted; Price = $s.Price; Talk = $s.Talk; Offer = $offer.Offer; Max = $offer.Max
        Note = (@($notes | Where-Object { $_ } | Select-Object -Unique) -join ' · '); Url = "https://haraj.com.sa/$($Ad.Id)/"
        Ask = $ask; Message = $(if ($d.Verdict -ne 'استبعد') { Get-SellerMessage $name $offer.Offer $ask })
    }
}

# A laptop that may fit, but whose ad does not say enough to know. It is sent with a warning, unless the ad gives away
# that it is outside the specs (weak or old processor, broken, Apple, or not a laptop after all).
$script:Outside = 'amd\s*(?:a[469]|e[12])-|(?:legion|ليجن) ?(?:go|قو|جو)(?![a-z\u0621-\u064A])|(?<![a-z])xg\d\d|celeron|سيلي?رون|pentium|بنتيوم|athlon|اثلون|(?<![a-z])atom(?![a-z])|(?<![a-z])sq[123](?![0-9])|core\s?m\d?(?![a-z0-9])|(?<![a-z0-9])(?:i|اي|اى)\s?-?\s?3(?![0-9])|core\s?2|كور\s?2|dual core|toshiba|توشيبا|apple|(?<![\u0621-\u064A])(?:ابل|ايباد)(?![\u0621-\u064A])|ipad|mac ?book|ماك ?بوك|(?:اصدار|موديل|جهاز|لابتوب) قديم|(?<![a-z])[tlx]\s?[1-4][0-9]0s?(?![0-9a-z])|(?<!(?:office|اوفيس|autocad|اوتوكاد)\s?)(?<![0-9])20(?:0\d|1\d)(?![0-9])|جيل\s+(?:ال)?(?:اول|ثاني|تاني|ثالث|تالت|رابع)(?!\s*عشر)'
$script:NotLaptop = '^\W*(?:طاول|مات |عروض|تصفيه)|رامات|ddr\s?[345]|(?:سامسونج|samsung|galaxy|جالكسي)\s*(?:galaxy|جالكسي)?\s*(?:s|a|z|اي|اس)\s?\d|rog ally|(?:الاي|ally)(?![\u0621-\u064Aa-z])|legion go|ليجن قو|steam ?deck|ستيم ?ديك|(?<![\u0621-\u064A])(?:جوال|تابلت|ايفون)|tablet|monitor|شاش[هة] (?:العاب|قيمنق|كمبيوتر)|(?:كرت|كارت) شاش[هة]\s*$|بي سي|(?<![a-z])pc(?![a-z])'
function Test-Incomplete($s, $r) {
    if ($s.Skip -or $s.Mac -or $s.Many -or $s.Broken -or $s.CardKind -eq 'other' -or $s.Sticker -eq 'old' -or $s.Family -eq 'i3') { return $false }
    if (-not ($r.Verdict -eq 'هاته' -or ($r.Verdict -eq 'راجع' -and $r.Why -match 'معلومات ناقصة|معالج AMD'))) { return $false }
    if ($s.All -match $script:Outside) { return $false }
    $start = $s.All.Substring(0, [Math]::Min($s.Title.Length + 60, $s.All.Length))
    $s.All -match $script:LaptopWords -and $s.Title -notmatch $script:NotLaptop -and ($s.Title -match $script:LaptopWords -or $start -notmatch $script:NotLaptop)
}

function Format-Money($n) { ([double]$n).ToString('N0', [Globalization.CultureInfo]::InvariantCulture) + ' ريال' }

# Section 10, with your two prices moved to the top so they are seen first.
function Format-Result($r, $Number, $Age) {
    $none = 'غير مذكور'
    @(
        if ($r.Warning) { $r.Warning; '' }
        "💰 أعرض عليه: $(if ($r.Offer) { Format-Money $r.Offer } else { 'محتاج سعر مني' })"
        "🔝 أقصى سعر: $(if ($r.Max) { Format-Money $r.Max } else { 'محتاج سعر مني' })"
        ''
        "رقم الإعلان: $Number"
        "القرار: $($r.Verdict)"
        "الجهاز: $($r.Name)"
        "الحالة: $($r.State)"
        "المعالج والجيل: $($r.Cpu)"
        "كارت الشاشة: $($r.Card)"
        "الرام والتخزين: $(if ($r.Ram) { $r.Ram } else { $none }) / $(if ($r.Disk) { $r.Disk } else { $none })"
        "المدينة: $(if ($r.City) { $r.City } else { $none })"
        "تاريخ الإعلان: $(if ($Age) { $Age } else { $none })"
        "السعر المعروض: $(if ($r.Price) { Format-Money $r.Price } else { $none })"
        "التفاوض: $($r.Talk)"
        "ملاحظة: $($r.Note)"
        "الرابط: $($r.Url)"
        "الرسالة: $($r.Message)"
        "الموافقة: في انتظار موافقتك (اضغط الزرار، أو اكتب: موافق $Number)"
    ) -join "`n"
}

# ---------- approval ----------
# $Book is a hashtable: number -> @{ id; name; message; status; approved }. "approved" is the exact text you approved.

# Reads one reply of yours. Only these exact forms count; anything else, or someone else's message, changes nothing.
function Read-Approval($Book, $Text, $FromId, $OwnerId, [switch]$Forwarded) {
    if (-not $OwnerId -or "$FromId" -ne "$OwnerId" -or $Forwarded) { return $null }
    $t = (Get-Norm $Text).Trim() -replace '\s+', ' '
    if ($t -match '^(موافق|ارفض) (\d{1,6})$') { $verb = $Matches[1]; $n = $Matches[2]; $price = 0 }
    elseif ($t -match '^عدل (\d{1,6}) (?:الي|ل|لـ) ?(\d{3,5})$') { $verb = 'عدل'; $n = $Matches[1]; $price = [int]$Matches[2] }
    else { return $null }
    $n = "$([int]$n)"
    $item = $Book[$n]
    if (-not $item) { return [pscustomobject]@{ Number = $n; Action = 'missing' } }
    switch ($verb) {
        'موافق' { if ($item.status -ne 'pending') { return [pscustomobject]@{ Number = $n; Action = "already-$($item.status)" } }; $item.status = 'approved'; $item.approved = $item.message }
        'ارفض' { $item.status = 'rejected'; $item.approved = $null }
        'عدل' { $item.message = Get-SellerMessage $item.name $price @(); $item.status = 'pending'; $item.approved = $null }   # a new text needs a new approval
    }
    [pscustomobject]@{ Number = $n; Action = $(switch ($verb) { 'موافق' { 'approved' } 'ارفض' { 'rejected' } 'عدل' { 'changed' } }) }
}

# The only way to get a message out for sending. It stops unless you approved this very text, and works once.
function Get-ApprovedMessage($Book, $Number) {
    $item = $Book["$Number"]
    if (-not $item -or $item.status -ne 'approved' -or -not $item.approved -or $item.approved -cne $item.message) { throw "Message $Number is not approved." }
    $item.status = 'released'
    $item.approved
}
