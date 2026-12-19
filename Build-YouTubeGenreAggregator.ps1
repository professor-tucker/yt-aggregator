<#
.SYNOPSIS
    HuggingPhaze-Style YouTube Genre & Big-Data Aggregator
    - Scrapes related YouTube videos/genres using yt-dlp (zero API cost)
    - High-contrast black/charcoal/bright-green UI with traffic-light status indicators
    - Exports structured JSON & CSV
    - Pushes artifacts to GitHub
    - Optional YouTube Data API v3 playlist sync
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ==========================================
# CONFIGURATION & THEME (HuggingPhaze Style)
# ==========================================
$Global:WorkDir = "C:\src\yt-aggregator"
$Global:DataDir = Join-Path $Global:WorkDir "data"
$Global:OutputJson = Join-Path $Global:DataDir "aggregated_playlist.json"
$Global:OutputCsv  = Join-Path $Global:DataDir "aggregated_playlist.csv"

if (!(Test-Path $Global:DataDir)) { New-Item -ItemType Directory -Path $Global:DataDir -Force | Out-Null }

# Colors
$ColorBg        = [System.Drawing.Color]::FromArgb(0, 0, 0)        # Pure Black
$ColorSurface   = [System.Drawing.Color]::FromArgb(24, 24, 24)     # Charcoal Grey
$ColorGreen     = [System.Drawing.Color]::FromArgb(0, 255, 65)     # Bright Terminal Green
$ColorAmber     = [System.Drawing.Color]::FromArgb(255, 191, 0)    # Amber / Caution
$ColorRed       = [System.Drawing.Color]::FromArgb(255, 59, 48)    # Red / Alert
$ColorText      = [System.Drawing.Color]::FromArgb(0, 255, 65)
$FontMono       = New-Object System.Drawing.Font("Consolas", 10, [System.Drawing.FontStyle]::Regular)
$FontBold       = New-Object System.Drawing.Font("Consolas", 11, [System.Drawing.FontStyle]::Bold)
$FontTitle      = New-Object System.Drawing.Font("Consolas", 14, [System.Drawing.FontStyle]::Bold)

$Global:AggregatedItems = [System.Collections.ArrayList]::new()

# ==========================================
# HELPER FUNCTIONS
# ==========================================
function Update-Status($Label, $Text, $Level) {
    $Label.Text = "[STATUS] $Text"
    switch ($Level) {
        "OK"      { $Label.ForeColor = $ColorGreen }
        "WARN"    { $Label.ForeColor = $ColorAmber }
        "ERROR"   { $Label.ForeColor = $ColorRed }
        default   { $Label.ForeColor = $ColorGreen }
    }
    [System.Windows.Forms.Application]::DoEvents()
}

function Invoke-BigDataQuery {
    param(
        [string]$SeedInput,
        [string]$Genres,
        [int]$MaxPerQuery = 15,
        [System.Windows.Forms.ListBox]$ListBox,
        [System.Windows.Forms.Label]$StatusLabel
    )

    if (-not (Get-Command "yt-dlp" -ErrorAction SilentlyContinue)) {
        Update-Status $StatusLabel "yt-dlp not found! Run: winget install yt-dlp.yt-dlp" "ERROR"
        return
    }

    Update-Status $StatusLabel "Building big-data query matrix..." "WARN"

    # Parse seeds and genres into cross-joined search queries
    $seedList  = $SeedInput -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    $genreList = $Genres -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ }

    $queries = [System.Collections.ArrayList]::new()
    foreach ($s in $seedList) {
        [void]$queries.Add("$s official audio")
        foreach ($g in $genreList) {
            [void]$queries.Add("$s $g mix")
        }
    }
    if ($seedList.Count -eq 0) {
        foreach ($g in $genreList) {
            [void]$queries.Add("best $g music playlist")
        }
    }

    $seenIds = @{}
    foreach ($item in $Global:AggregatedItems) { $seenIds[$item.id] = $true }

    $totalAdded = 0
    foreach ($q in $queries) {
        Update-Status $StatusLabel "Querying YouTube: '$q' (limit $MaxPerQuery)..." "WARN"
        $searchArg = "ytsearch${MaxPerQuery}:${q}"
        try {
            $rawLines = & yt-dlp --flat-playlist --dump-json --no-warnings $searchArg 2>$null
            foreach ($line in $rawLines) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                $obj = $line | ConvertFrom-Json
                if ($obj.id -and -not $seenIds.ContainsKey($obj.id)) {
                    $seenIds[$obj.id] = $true
                    $entry = [PSCustomObject]@{
                        id          = $obj.id
                        title       = $obj.title
                        channel     = $obj.uploader
                        duration    = $obj.duration
                        views       = $obj.view_count
                        query_seed  = $q
                        url         = "https://www.youtube.com/watch?v=$($obj.id)"
                        selected    = $true
                        added_at    = (Get-Date -Format "o")
                    }
                    [void]$Global:AggregatedItems.Add($entry)
                    $display = "[$($entry.channel)] $($entry.title) ($($entry.views) views)"
                    [void]$ListBox.Items.Add($display)
                    $totalAdded++
                }
            }
        } catch {
            Update-Status $StatusLabel "Query warning on '$q': $($_.Exception.Message)" "ERROR"
        }
    }

    # Save structured outputs automatically
    $Global:AggregatedItems | ConvertTo-Json -Depth 4 | Set-Content -Path $Global:OutputJson -Encoding UTF8
    $Global:AggregatedItems | Export-Csv -Path $Global:OutputCsv -NoTypeInformation -Encoding UTF8

    Update-Status $StatusLabel "Done! Added $totalAdded unique tracks. Total: $($Global:AggregatedItems.Count) | Saved JSON/CSV." "OK"
}

function Push-ToGitHub {
    param(
        [string]$RepoPath,
        [string]$CommitMsg,
        [System.Windows.Forms.Label]$StatusLabel
    )
    if (-not (Get-Command "git" -ErrorAction SilentlyContinue)) {
        Update-Status $StatusLabel "Git not found! Install Git first." "ERROR"
        return
    }
    if (!(Test-Path (Join-Path $RepoPath ".git"))) {
        Update-Status $StatusLabel "No .git repo found at $RepoPath. Initialize git first." "ERROR"
        return
    }
    try {
        Update-Status $StatusLabel "Staging & pushing to GitHub..." "WARN"
        Push-Location $RepoPath
        git add . 2>&1 | Out-Null
        git commit -m "$CommitMsg" 2>&1 | Out-Null
        $pushOut = git push 2>&1
        Pop-Location
        Update-Status $StatusLabel "GitHub Push Complete! ($CommitMsg)" "OK"
    } catch {
        Pop-Location
        Update-Status $StatusLabel "Git push failed: $($_.Exception.Message)" "ERROR"
    }
}

function Sync-YouTubePlaylist {
    param(
        [string]$PlaylistName,
        [string]$AccessToken,
        [System.Windows.Forms.Label]$StatusLabel
    )
    if ([string]::IsNullOrWhiteSpace($AccessToken)) {
        Update-Status $StatusLabel "No OAuth token provided. Opening YouTube playlist links locally instead..." "WARN"
        $ids = ($Global:AggregatedItems | Select-Object -First 50 | ForEach-Object { $_.id }) -join ","
        if ($ids) {
            $queueUrl = "https://www.youtube.com/watch_videos?video_ids=$ids"
            Start-Process $queueUrl
            Update-Status $StatusLabel "Launched instant YouTube queue (up to 50 tracks) in browser!" "OK"
        }
        return
    }

    try {
        Update-Status $StatusLabel "Creating private YouTube playlist '$PlaylistName'..." "WARN"
        $headers = @{
            "Authorization" = "Bearer $AccessToken"
            "Content-Type"  = "application/json"
        }
        $body = @{
            snippet = @{
                title       = $PlaylistName
                description = "Aggregated via HuggingPhaze YouTube Big-Data Script"
            }
            status = @{
                privacyStatus = "private"
            }
        } | ConvertTo-Json -Depth 5

        $plResp = Invoke-RestMethod -Uri "https://www.googleapis.com/youtube/v3/playlists?part=snippet,status" -Method Post -Headers $headers -Body $body
        $playlistId = $plResp.id

        $count = 0
        foreach ($item in ($Global:AggregatedItems | Select-Object -First 50)) {
            $itemBody = @{
                snippet = @{
                    playlistId = $playlistId
                    resourceId = @{
                        kind    = "youtube#video"
                        videoId = $item.id
                    }
                }
            } | ConvertTo-Json -Depth 5
            Invoke-RestMethod -Uri "https://www.googleapis.com/youtube/v3/playlistItems?part=snippet" -Method Post -Headers $headers -Body $itemBody | Out-Null
            $count++
            Update-Status $StatusLabel "Syncing to YouTube ($count / $([Math]::Min(50, $Global:AggregatedItems.Count)))..." "WARN"
        }
        Update-Status $StatusLabel "Synced $count tracks to YouTube Playlist ID: $playlistId" "OK"
    } catch {
        Update-Status $StatusLabel "YouTube API error: $($_.Exception.Message)" "ERROR"
    }
}

# ==========================================
# BUILD WINDOWS FORMS UI (High-Contrast)
# ==========================================
$Form = New-Object System.Windows.Forms.Form
$Form.Text = "HUGGINGPHAZE // YOUTUBE GENRE AGGREGATOR"
$Form.Size = New-Object System.Drawing.Size(920, 740)
$Form.StartPosition = "CenterScreen"
$Form.BackColor = $ColorBg
$Form.ForeColor = $ColorText
$Form.Font = $FontMono

# Header
$LblTitle = New-Object System.Windows.Forms.Label
$LblTitle.Text = ">> YOUTUBE BIG-DATA GENRE & PLAYLIST AGGREGATOR"
$LblTitle.Font = $FontTitle
$LblTitle.ForeColor = $ColorGreen
$LblTitle.Location = New-Object System.Drawing.Point(20, 15)
$LblTitle.Size = New-Object System.Drawing.Size(860, 30)
$Form.Controls.Add($LblTitle)

# Seed Songs / Artists Input
$LblSeeds = New-Object System.Windows.Forms.Label
$LblSeeds.Text = "Seed Songs / Artists (comma-separated):"
$LblSeeds.Location = New-Object System.Drawing.Point(20, 55)
$LblSeeds.Size = New-Object System.Drawing.Size(420, 22)
$Form.Controls.Add($LblSeeds)

$TxtSeeds = New-Object System.Windows.Forms.TextBox
$TxtSeeds.Location = New-Object System.Drawing.Point(20, 78)
$TxtSeeds.Size = New-Object System.Drawing.Size(420, 28)
$TxtSeeds.BackColor = $ColorSurface
$TxtSeeds.ForeColor = $ColorGreen
$TxtSeeds.BorderStyle = "FixedSingle"
$TxtSeeds.Text = "Synthwave, Daft Punk, Lo-fi Chill"
$Form.Controls.Add($TxtSeeds)

# Related Genres Input
$LblGenres = New-Object System.Windows.Forms.Label
$LblGenres.Text = "Related Genres to Cross-Query (comma-separated):"
$LblGenres.Location = New-Object System.Drawing.Point(460, 55)
$LblGenres.Size = New-Object System.Drawing.Size(420, 22)
$Form.Controls.Add($LblGenres)

$TxtGenres = New-Object System.Windows.Forms.TextBox
$TxtGenres.Location = New-Object System.Drawing.Point(460, 78)
$TxtGenres.Size = New-Object System.Drawing.Size(420, 28)
$TxtGenres.BackColor = $ColorSurface
$TxtGenres.ForeColor = $ColorGreen
$TxtGenres.BorderStyle = "FixedSingle"
$TxtGenres.Text = "Retrowave, Cyberpunk, Ambient"
$Form.Controls.Add($TxtGenres)

# Limit per query + Query Button
$LblLimit = New-Object System.Windows.Forms.Label
$LblLimit.Text = "Max per query:"
$LblLimit.Location = New-Object System.Drawing.Point(20, 120)
$LblLimit.Size = New-Object System.Drawing.Size(120, 25)
$Form.Controls.Add($LblLimit)

$NumLimit = New-Object System.Windows.Forms.NumericUpDown
$NumLimit.Location = New-Object System.Drawing.Point(145, 118)
$NumLimit.Size = New-Object System.Drawing.Size(70, 26)
$NumLimit.Minimum = 5
$NumLimit.Maximum = 50
$NumLimit.Value = 15
$NumLimit.BackColor = $ColorSurface
$NumLimit.ForeColor = $ColorGreen
$Form.Controls.Add($NumLimit)

$BtnAggregate = New-Object System.Windows.Forms.Button
$BtnAggregate.Text = "[ RUN BIG-DATA QUERY ]"
$BtnAggregate.Font = $FontBold
$BtnAggregate.Location = New-Object System.Drawing.Point(240, 114)
$BtnAggregate.Size = New-Object System.Drawing.Size(260, 34)
$BtnAggregate.BackColor = $ColorSurface
$BtnAggregate.ForeColor = $ColorGreen
$BtnAggregate.FlatStyle = "Flat"
$BtnAggregate.FlatAppearance.BorderColor = $ColorGreen
$BtnAggregate.FlatAppearance.BorderSize = 2
$Form.Controls.Add($BtnAggregate)

$BtnClear = New-Object System.Windows.Forms.Button
$BtnClear.Text = "[ CLEAR LIST ]"
$BtnClear.Font = $FontBold
$BtnClear.Location = New-Object System.Drawing.Point(515, 114)
$BtnClear.Size = New-Object System.Drawing.Size(150, 34)
$BtnClear.BackColor = $ColorSurface
$BtnClear.ForeColor = $ColorAmber
$BtnClear.FlatStyle = "Flat"
$BtnClear.FlatAppearance.BorderColor = $ColorAmber
$BtnClear.FlatAppearance.BorderSize = 2
$Form.Controls.Add($BtnClear)

$BtnRemoveSel = New-Object System.Windows.Forms.Button
$BtnRemoveSel.Text = "[ DROP SELECTED ]"
$BtnRemoveSel.Font = $FontBold
$BtnRemoveSel.Location = New-Object System.Drawing.Point(680, 114)
$BtnRemoveSel.Size = New-Object System.Drawing.Size(200, 34)
$BtnRemoveSel.BackColor = $ColorSurface
$BtnRemoveSel.ForeColor = $ColorRed
$BtnRemoveSel.FlatStyle = "Flat"
$BtnRemoveSel.FlatAppearance.BorderColor = $ColorRed
$BtnRemoveSel.FlatAppearance.BorderSize = 2
$Form.Controls.Add($BtnRemoveSel)

# Results ListBox
$LblResults = New-Object System.Windows.Forms.Label
$LblResults.Text = "Aggregated Suggestions & Additions (JSON/CSV auto-saved to C:\src\yt-aggregator\data):"
$LblResults.Location = New-Object System.Drawing.Point(20, 162)
$LblResults.Size = New-Object System.Drawing.Size(860, 22)
$Form.Controls.Add($LblResults)

$ListResults = New-Object System.Windows.Forms.ListBox
$ListResults.Location = New-Object System.Drawing.Point(20, 186)
$ListResults.Size = New-Object System.Drawing.Size(860, 340)
$ListResults.BackColor = $ColorSurface
$ListResults.ForeColor = $ColorGreen
$ListResults.BorderStyle = "FixedSingle"
$ListResults.HorizontalScrollbar = $true
$Form.Controls.Add($ListResults)

# GitHub & YouTube Integration Section
$LblRepo = New-Object System.Windows.Forms.Label
$LblRepo.Text = "GitHub Local Repo Path:"
$LblRepo.Location = New-Object System.Drawing.Point(20, 540)
$LblRepo.Size = New-Object System.Drawing.Size(220, 22)
$Form.Controls.Add($LblRepo)

$TxtRepo = New-Object System.Windows.Forms.TextBox
$TxtRepo.Location = New-Object System.Drawing.Point(20, 563)
$TxtRepo.Size = New-Object System.Drawing.Size(420, 26)
$TxtRepo.BackColor = $ColorSurface
$TxtRepo.ForeColor = $ColorGreen
$TxtRepo.BorderStyle = "FixedSingle"
$TxtRepo.Text = $Global:WorkDir
$Form.Controls.Add($TxtRepo)

$LblToken = New-Object System.Windows.Forms.Label
$LblToken.Text = "YouTube OAuth Token (Optional - leave blank for Instant Browser Queue):"
$LblToken.Location = New-Object System.Drawing.Point(460, 540)
$LblToken.Size = New-Object System.Drawing.Size(420, 22)
$Form.Controls.Add($LblToken)

$TxtToken = New-Object System.Windows.Forms.TextBox
$TxtToken.Location = New-Object System.Drawing.Point(460, 563)
$TxtToken.Size = New-Object System.Drawing.Size(420, 26)
$TxtToken.BackColor = $ColorSurface
$TxtToken.ForeColor = $ColorAmber
$TxtToken.BorderStyle = "FixedSingle"
$TxtToken.UseSystemPasswordChar = $true
$Form.Controls.Add($TxtToken)

$BtnPushGit = New-Object System.Windows.Forms.Button
$BtnPushGit.Text = "[ 1. PUSH JSON/CSV TO GITHUB ]"
$BtnPushGit.Font = $FontBold
$BtnPushGit.Location = New-Object System.Drawing.Point(20, 602)
$BtnPushGit.Size = New-Object System.Drawing.Size(420, 40)
$BtnPushGit.BackColor = $ColorSurface
$BtnPushGit.ForeColor = $ColorAmber
$BtnPushGit.FlatStyle = "Flat"
$BtnPushGit.FlatAppearance.BorderColor = $ColorAmber
$BtnPushGit.FlatAppearance.BorderSize = 2
$Form.Controls.Add($BtnPushGit)

$BtnSyncYT = New-Object System.Windows.Forms.Button
$BtnSyncYT.Text = "[ 2. SAVE TO YOUTUBE PROFILE / QUEUE ]"
$BtnSyncYT.Font = $FontBold
$BtnSyncYT.Location = New-Object System.Drawing.Point(460, 602)
$BtnSyncYT.Size = New-Object System.Drawing.Size(420, 40)
$BtnSyncYT.BackColor = $ColorSurface
$BtnSyncYT.ForeColor = $ColorGreen
$BtnSyncYT.FlatStyle = "Flat"
$BtnSyncYT.FlatAppearance.BorderColor = $ColorGreen
$BtnSyncYT.FlatAppearance.BorderSize = 2
$Form.Controls.Add($BtnSyncYT)

# Status Bar
$LblStatus = New-Object System.Windows.Forms.Label
$LblStatus.Text = "[STATUS] Ready. Enter seeds & genres, then hit RUN BIG-DATA QUERY."
$LblStatus.Font = $FontBold
$LblStatus.ForeColor = $ColorGreen
$LblStatus.Location = New-Object System.Drawing.Point(20, 658)
$LblStatus.Size = New-Object System.Drawing.Size(860, 30)
$Form.Controls.Add($LblStatus)

# ==========================================
# EVENT HANDLERS
# ==========================================
$BtnAggregate.Add_Click({
    Invoke-BigDataQuery -SeedInput $TxtSeeds.Text -Genres $TxtGenres.Text -MaxPerQuery ([int]$NumLimit.Value) -ListBox $ListResults -StatusLabel $LblStatus
})

$BtnClear.Add_Click({
    $Global:AggregatedItems.Clear()
    $ListResults.Items.Clear()
    Update-Status $LblStatus "List cleared." "WARN"
})

$BtnRemoveSel.Add_Click({
    $idx = $ListResults.SelectedIndex
    if ($idx -ge 0) {
        $Global:AggregatedItems.RemoveAt($idx)
        $ListResults.Items.RemoveAt($idx)
        $Global:AggregatedItems | ConvertTo-Json -Depth 4 | Set-Content -Path $Global:OutputJson -Encoding UTF8
        $Global:AggregatedItems | Export-Csv -Path $Global:OutputCsv -NoTypeInformation -Encoding UTF8
        Update-Status $LblStatus "Removed item #$idx and updated JSON/CSV." "OK"
    }
})

$BtnPushGit.Add_Click({
    $msg = "Update aggregated YouTube playlist ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))"
    Push-ToGitHub -RepoPath $TxtRepo.Text -CommitMsg $msg -StatusLabel $LblStatus
})

$BtnSyncYT.Add_Click({
    $plName = "HuggingPhaze Mix - $(Get-Date -Format 'yyyy-MM-dd')"
    Sync-YouTubePlaylist -PlaylistName $plName -AccessToken $TxtToken.Text -StatusLabel $LblStatus
})

[void]$Form.ShowDialog()