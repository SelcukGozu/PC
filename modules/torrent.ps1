# ====================================================================
# MODÜL: TORRENT HIZLANDIRMA (uTorrent Web / BitTorrent Web)
# ====================================================================
# Yapılanlar:
#  1. settings.dat yedeklenir; bağlantı, DHT, PEX, UPnP ayarları hız için düzenlenir
#  2. (İsteğe bağlı) Yükleme hızı hattın %80'ine sınırlanır (indirmeyi boğmasın diye)
#  3. Windows Güvenlik Duvarı'na gelen bağlantı izni eklenir (Yönetici gerekir)
#  4. Windows TCP otomatik ayarlaması "normal" yapılır (Yönetici gerekir)
#  5. Güncel public tracker listesi panoya kopyalanır
# ====================================================================

$Latin1 = [System.Text.Encoding]::GetEncoding(28591)

# ---------------- Bencode okuma / yazma ----------------
function BencodeOku ([byte[]]$b, [ref]$i) {
    if ($i.Value -ge $b.Length) { throw "settings.dat bozuk veya beklenmeyen biçimde." }
    $c = [char]$b[$i.Value]
    if ($c -eq 'd') {
        $i.Value++
        $sozluk = [ordered]@{}
        while ([char]$b[$i.Value] -ne 'e') {
            $anahtar = $Latin1.GetString((BencodeOku $b $i))
            $sozluk[$anahtar] = BencodeOku $b $i
        }
        $i.Value++
        return $sozluk
    }
    if ($c -eq 'l') {
        $i.Value++
        $liste = New-Object System.Collections.ArrayList
        while ([char]$b[$i.Value] -ne 'e') { [void]$liste.Add((BencodeOku $b $i)) }
        $i.Value++
        return ,$liste
    }
    if ($c -eq 'i') {
        $son = [Array]::IndexOf($b, [byte][char]'e', $i.Value)
        $sayi = [int64]$Latin1.GetString($b, $i.Value + 1, $son - $i.Value - 1)
        $i.Value = $son + 1
        return $sayi
    }
    # Metin: <uzunluk>:<veri>  (bozulmasın diye byte[] olarak tutulur)
    $iki = [Array]::IndexOf($b, [byte][char]':', $i.Value)
    if ($iki -lt 0 -or ($iki - $i.Value) -gt 10) { throw "settings.dat bozuk veya beklenmeyen biçimde." }
    $uzunluk = [int]$Latin1.GetString($b, $i.Value, $iki - $i.Value)
    $veri = [byte[]]::new($uzunluk)
    [Array]::Copy($b, $iki + 1, $veri, 0, $uzunluk)
    $i.Value = $iki + 1 + $uzunluk
    return ,$veri
}

function BencodeYaz ($deger, [System.IO.MemoryStream]$s) {
    if ($deger -is [System.Collections.IDictionary]) {
        $s.WriteByte([byte][char]'d')
        # Bencode anahtarları ham bayt sırasına göre dizilmelidir
        $anahtarlar = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $deger.Keys) { $anahtarlar.Add([string]$k) }
        $anahtarlar.Sort([System.StringComparer]::Ordinal)
        foreach ($k in $anahtarlar) {
            BencodeYaz ([byte[]]$Latin1.GetBytes($k)) $s
            BencodeYaz $deger[$k] $s
        }
        $s.WriteByte([byte][char]'e')
    } elseif ($deger -is [byte[]]) {
        $on = $Latin1.GetBytes("$($deger.Length):")
        $s.Write($on, 0, $on.Length)
        $s.Write($deger, 0, $deger.Length)
    } elseif ($deger -is [System.Collections.IList]) {
        $s.WriteByte([byte][char]'l')
        foreach ($e in $deger) { BencodeYaz $e $s }
        $s.WriteByte([byte][char]'e')
    } else {
        $t = $Latin1.GetBytes("i$([int64]$deger)e")
        $s.Write($t, 0, $t.Length)
    }
}

function AyarlariDuzenle ($DosyaYolu, $Ayarlar) {
    $baytlar = [System.IO.File]::ReadAllBytes($DosyaYolu)
    $konum = 0
    $sozluk = BencodeOku $baytlar ([ref]$konum)
    if ($sozluk -isnot [System.Collections.IDictionary]) { throw "settings.dat beklenen biçimde değil." }

    foreach ($k in $Ayarlar.Keys) {
        $eski = if ($sozluk.Contains($k)) { $sozluk[$k] } else { "(varsayılan)" }
        $sozluk[$k] = [int64]$Ayarlar[$k]
        Write-Host ("   {0,-22} {1,-12} -> {2}" -f $k, $eski, $Ayarlar[$k]) -ForegroundColor DarkGray
    }
    # .fileguard, dosyanın eski içeriğinin özetidir; değiştirilen dosyada silinmezse program ayarları reddeder
    if ($sozluk.Contains('.fileguard')) { $sozluk.Remove('.fileguard') }

    $akis = New-Object System.IO.MemoryStream
    BencodeYaz $sozluk $akis
    [System.IO.File]::WriteAllBytes($DosyaYolu, $akis.ToArray())
}

# ---------------- Başlangıç ----------------
Clear-Host
Write-Host "--- TORRENT HIZLANDIRMA (uTorrent Web / BitTorrent Web) ---" -ForegroundColor Yellow

$Istemciler = @(
    @{ Ad = "uTorrent Web";    Klasor = "$env:APPDATA\uTorrent Web";    Exe = "utweb.exe" },
    @{ Ad = "BitTorrent Web";  Klasor = "$env:APPDATA\BitTorrent Web";  Exe = "btweb.exe" }
)
$Bulunanlar = @($Istemciler | Where-Object { Test-Path (Join-Path $_.Klasor "settings.dat") })

if ($Bulunanlar.Count -eq 0) {
    Write-Host "`nuTorrent Web veya BitTorrent Web bulunamadı (AppData\Roaming altında settings.dat yok)." -ForegroundColor Red
    Write-Host "Programı en az bir kez açıp kapattıktan sonra tekrar deneyin." -ForegroundColor DarkGray
    return
}

$Yonetici = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $Yonetici) {
    Write-Host "`n[UYARI] Yönetici olarak çalışmıyorsunuz: Güvenlik duvarı ve TCP adımları atlanacak." -ForegroundColor DarkYellow
}

# Yükleme sınırı (isteğe bağlı)
Write-Host "`nYükleme (upload) hızı sınırsızken hattı doldurur ve İNDİRMEYİ yavaşlatır."
$UploadMbps = Read-Host "İnternetinizin YÜKLEME hızı kaç Mbps? (Bilmiyorsanız boş bırakıp Enter)"
$UploadKBs = $null
if ($UploadMbps -match '^\s*\d+([.,]\d+)?\s*$') {
    $mbps = [double]($UploadMbps.Trim().Replace(',', '.'))
    # Mbps -> KB/s, hattın %80'i
    $UploadKBs = [int][Math]::Max(10, [Math]::Floor($mbps * 1000 / 8 * 0.8))
    Write-Host "Yükleme sınırı $UploadKBs KB/s olarak ayarlanacak." -ForegroundColor Cyan
}

# Hız ayarları (uTorrent çekirdeği ayar adları)
$HizAyarlari = [ordered]@{
    "conns_globally"       = 500   # Toplam bağlantı
    "conns_per_torrent"    = 150   # Torrent başına bağlantı
    "ul_slots_per_torrent" = 8     # Torrent başına yükleme yuvası
    "net.max_halfopen"     = 100   # Aynı anda açılan yarı-açık bağlantı
    "bt.connect_speed"     = 50    # Saniyede kurulan yeni bağlantı
    "max_dl_rate"          = 0     # İndirme sınırı yok
    "dht"                  = 1     # DHT açık (daha çok kaynak bulur)
    "pex"                  = 1     # Eşler arası kaynak paylaşımı açık
    "lsd"                  = 1     # Yerel ağda kaynak bulma açık
    "upnp"                 = 1     # Modemde port otomatik açılsın
    "natpmp"               = 1
}
if ($UploadKBs) { $HizAyarlari["max_ul_rate"] = $UploadKBs }

foreach ($ist in $Bulunanlar) {
    $ayarDosyasi = Join-Path $ist.Klasor "settings.dat"
    $exeYolu = Join-Path $ist.Klasor $ist.Exe
    Write-Host "`n>>> $($ist.Ad) bulundu: $($ist.Klasor)" -ForegroundColor Cyan

    # Program açıkken ayar dosyasını kapanırken ezer; önce kapatılmalı
    $surec = Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($ist.Exe)) -ErrorAction SilentlyContinue
    $calisiyordu = [bool]$surec
    if ($surec) {
        $cevap = Read-Host "$($ist.Ad) açık. Ayarlar için kapatılması gerekiyor. Kapatılsın mı? (E/H)"
        if ($cevap -notmatch '^[eEyY]') { Write-Host "Atlandı." -ForegroundColor DarkYellow; continue }
        if ($surec[0].Path) { $exeYolu = $surec[0].Path }
        $surec | Stop-Process -Force
        Start-Sleep 3
    }

    # 1. Yedek + ayarlar
    $yedek = "$ayarDosyasi.yedek-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item $ayarDosyasi $yedek -Force
    Write-Host "Yedek alındı: $yedek" -ForegroundColor DarkGray
    try {
        AyarlariDuzenle $ayarDosyasi $HizAyarlari
        Write-Host "[OK] Hız ayarları yazıldı." -ForegroundColor Green
    } catch {
        Copy-Item $yedek $ayarDosyasi -Force
        Write-Host "[HATA] Ayarlar yazılamadı, yedek geri yüklendi. Detay: $_" -ForegroundColor Red
    }

    # 2. Güvenlik duvarı
    if ($Yonetici -and (Test-Path $exeYolu)) {
        foreach ($proto in "TCP", "UDP") {
            $kuralAdi = "$($ist.Ad) Hizlandirma ($proto)"
            Get-NetFirewallRule -DisplayName $kuralAdi -ErrorAction SilentlyContinue | Remove-NetFirewallRule
            New-NetFirewallRule -DisplayName $kuralAdi -Direction Inbound -Program $exeYolu -Protocol $proto -Action Allow -Profile Any | Out-Null
        }
        Write-Host "[OK] Güvenlik duvarı izinleri eklendi." -ForegroundColor Green
    }

    if ($calisiyordu -and (Test-Path $exeYolu)) { Start-Process $exeYolu }
}

# 3. TCP otomatik ayarlama
if ($Yonetici) {
    netsh int tcp set global autotuninglevel=normal | Out-Null
    Write-Host "`n[OK] TCP otomatik ayarlama 'normal' yapıldı." -ForegroundColor Green
}

# 4. Tracker listesi
try {
    $trackerlar = Invoke-RestMethod -Uri "https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best.txt"
    Set-Clipboard -Value $trackerlar
    Write-Host "[OK] Güncel tracker listesi panoya kopyalandı." -ForegroundColor Green
    Write-Host "     Yavaş bir torrentte: Torrent > Özellikler/Trackerlar alanına yapıştırın (Ctrl+V)." -ForegroundColor DarkGray
} catch {
    Write-Host "Tracker listesi indirilemedi, bu adım atlandı." -ForegroundColor DarkYellow
}

Write-Host "`n[BAŞARILI] Torrent hızlandırma tamamlandı!" -ForegroundColor Green
Write-Host "Not: Hız en çok kaynak (seed) sayısına bağlıdır; az seed'li torrentler yine yavaş olabilir." -ForegroundColor DarkGray
Write-Host "Geri almak için settings.dat.yedek-* dosyasını settings.dat olarak geri koyun." -ForegroundColor DarkGray
