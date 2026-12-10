<#
.SYNOPSIS
    Isolated end-to-end test suite for the dotfiles persona system.

.DESCRIPTION
    Verifies base bootstrap (without PERSONA), all four secret backends
    (1password, bitwarden, gopass, local), SOPS+age decryption, generated
    gitconfig/SSH files, multi-SSH-key routing, OS keychain bootstrap,
    strict one-way recipient policy, persona:reset, and WSL relay gating.

    All mise/fnox invocations run in an isolated temporary directory with all
    `~/` paths rewritten and verified absent before execution so Rust's
    SHGetKnownFolderPath(FOLDERID_Profile) expansion on Windows can never
    touch the real user profile.

.EXAMPLE
    pwsh -NoProfile -File tests/persona.ps1
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).Path
# Post-quantum + classic public keys while the classic keys are being retired.
$adminPublicKeys = @(
    'age1pq1qlzheysvwksvzqgg7ehr473d0p4605w4vymmjgv0mzzlase3qetrhx7xpdnqw7gncv0uvsqg3fr2w7065dnfcchj3suyd930unz3a85m24yyva05v4ckprrqdhjvjakc3mszcxandd7ylkwp6ccxz8g2dzjk8vg9yxhamvnlel3389htrylzrnchk3fyrcfqglgxpahmc6jsyfjcdyult9p4aajqqupv0myccq4yzjra3am0da5p783sgvxk2aejg78k733jngd3rxdu9yhsga2wdfcsw5t0mzj5ezcyxmwlc4wq5zas8wt5p4tjckd6krv8z5fh0qs60u7d977v2mc3zx20s2u2hq2wf3972zsgdwlz4fdnpjlp2gql9qa9z89pnsxqjcxx2jk0d92g7fgpr7w2a6acdpxcvqae5zqdpqd2k9cr4hwer6d2t2fz6gyppcdtgh9frfrpjrm3nwp5hs9atw42u2nxcu6ykftufdzwp35u0sc5f4sk0zw4dq7yrgaq6s4kkzafxutme4wufexfvx3tw96wpv3ddq36k26prj6lfy25v9y367cfktpxyqk3paptwp56zga7g7pmngep8pm9gk5k5v9cvjw5ggxfa7q8vdkced2djh45kx2ndnphk32thrl5gdkjyuckujd2yxumm0zcspm2d02vkxg3d2ds3zvauvug8jhu8wkf5s48jxjx7v3rnkt6fsrenvzlky4rpq9hf4ynyz9jupucrnefjsjv8jfp6de6l8fqwjv92t9uf3cygg4juuq080f87kcmw909rt7ekct8l4fdr44j6npt0zme9wzhh9tktep830tm43mte80jt0mlj5anm5yjt932v0rskqrv5ujsdpz7mdkq4xj9h9qppngavkhlq3jgmgrnvgmmrnqmn0wcrdfskswkvxqgd2jmm79s5q9qrgkvgxg4legx77c9708429ycs3e2xz7erycuq05h9euhpywejzlprgxu0vzyjhf6e2wmpwac30nwqlx6kzepdge8kv4mr2j5wzpxyv2zj3z4vrfzj5dmz6p2t85w829k7uz3lnr6kv89sa3j2pz2w76d27deje6ymdw85z58pgud0jy8fx587tgj3xumr0l8krg0x3kc665hqxm5xsnptrzddywx3qsys94qnuey4mqengw3xquh4y7f8dca4vzpgnxvjzkvspu0ezmu4zuds3q98ch6hem7ryv6zyfxhqg8kcvf7tlnxg4ptsmvrga730yu4ypuwheekzzjtxrhxdvxg65ajqryah55wp2qg4rayucuhsrr0379tuas5jq8skarge3tgwdg2jmnqxakzkv3qs9e24r5apfqajy323522c0fqury5qcfsz4f5psf3krk4u74rn7rky4cw33mxzk2hvvr37evwqhtm889365qwc4epta8ek20j0tsgc5a5wje7dnynq0fywknwtywzeglwqy8neturvyg0a0l5gk503qdwkyuy9qjx623wu3lza69ca8nqa93pzfgvlh9r740ndts33qc9fdkjs244rchkfpgyy4enzwasjnxpu6cl6wqku9xc3wmqxyx9fqqsqn32pqve3tpkh5jvukmzqse37xvk2y3t3wt0qt8kkfv4su3h7cgdeaxjtrdsjyh3w24hfnueytzgwuuxfejtr79kf72epp3lgrqwtcn2ev43t47v4qng968aj6etc7gxhwfxguz0pjx2jm3fgsxusdup0kurpgxweztnyx8pazgcwy6jz2pwweds5fh25dd3hexf20pfvtdp38526sfpzafw252k3js0vey8rla5yx7k3zndfuaph4yawq875a6uqq3l3p22nkyff6ph3y9hnezqrt6gh2640x3czdh2ffxnn7hmclfydsr56p4tehplsr07wmndv3d7mehggfjqjkn'
    'age150z0s36kl9vud8728c5e4zqq6nmyywekk76rwvjclcsfc8mrxuuqr0qfg6'
)
$commanderLockPublicKeys = @(
    'age1pq144f3prg9f8uukns5ujlhxyejyxvyxy7uetel03szzen2avrjjza8c2lpfcx6k7yzslqk9lyd8vmh78dm0aqv8jlug28uqqgvmcfg92gj8upc3d35wygujpvx9v6nmwxgj5dtypfcvg6hags9kl5hmxq293xeshdnvzffm62l2y42kgjn05p7247w02g0pfrvah6c5j732p87x3mjksuyzm9qz85h0vu340zns90lc6rhw2ewzdw8vvvy0czmczq0yesgz9m2ca6m4gl9x607nwvnfsgqjcd89auu4pym8840k3005wvx2g4x4fmusuh5rhj7g4gy5f9rkdn05s2glpr5gak7glhawu5u5vwy9c4ckl6qjs30frv0d35wvkztqug6e9gu5vdgj5mstsx8dsu2s3m36gwc59wy9gzw6xwf7xc66vd8ype88q68n2rluaym9779tkw8xwmcy9m2ez52d9eresmncfqssly6v7ygxtvxsy0e9gnne5cq3emv9vf9nf7zn27kgae6l0es0qnht8dzpfw65304cskzl0pyc4q9kr2np8qunfgz8x6ch3kfat9mdwysy98wk2mw8ayzt2a2zg2ehrlcjrchun9ae6j403cgs0xyc6g5q5efcuznw89rg8z6a77t82qj4d025udhgzcrx638ueuq4rex5hw69pudpgv58u48ems3e9apx93cx563cejslhn4g36hdey3n0l54gewew63z5m2m6kffes3f2qrej90e24kldfyant9x8p4vku87evqxqre8wsj34ntz97k08nc4svk8emu8tjxnt9sxxruds36sv5t7ymey3zh0x78823ejvuk29npsuv9k6a6qvdzc5nhxgx4ndpusl9uzmc23pgte5r5tne0set352exaws3p2dhtmztgearex00vxgt2rc6xh29jdkg8977g54zp0qf44vgjuhh8gmm4ys9s9asl4jlv846k739ply23ppx3rx603chgt6mrpcq5kucnprryzuzxgtyz4u837v490962puygxkqkc9swmguxh0zpgc9zw6ktyh8eusskujfx06vx9nnxks0nvpz7s268vuyj9r295wxxgelqe55qsu283n8mvdtxmss8gaw77ll4jxf85wtsd4szuydqhmpmw6hn666x54gwr4jwd8k2nys8ystlqtr62du2z7hdkrqzpuj2vttwg585s7xg42phceez2afdfpwew6ugnmtdszz56ku4v595z0kkjdf522sl0u5g5xehg5aca4xppgwm0zzjyqyfxr7zzw0z4krjkmd8days65hs2rwwc84qyfq4kyh68quswupd8335udgv4rg9ef69kq48hg52lrsedlyjjgdt7cltzzr49amje6ew40x7d9ulk6u9nq4rw4ttjt8ve4xnx7g2akzevgxp5zmytkkcq6gm90kzcnw4qej2z5nq5rjey48m9ndkd9kzhp6dhjqszerhqvgntxgftptu4ym8rncr327gn7wf2jds6q2gqf2uhu5q286n03e0wvspwu545qeqrf63rumephjuy9ywa9kx3s5qsgvnt23scfqcu6u0d4j973v587n0cudsqxg4swn7p6f6lt40uztq246wfj24fjayequggvnrs832yxkzn3rqcmnh4au3u43vc6ys8e5qd9pqcgpu7nrgqft2xsp9g2ssjh4j7fd63v0svpndwtpskzkw7ktwjw22x408gdma57yfm3kylef2g0n34zch62mzgekgpra2vdvgwcwcgvg9mzk3p4u39yenxamk9p5uvejem5t5vy3wt2cwwxytqgvr0g4kd7a6ecwudmn4djccj2wfk569np292mumz7c79fjun97esvtq3pze2jj4gg95sfepp4dg27yjve6ahcylch0027qeya252lxzytley3e'
    'age1wl6h5q9g4vdw69zf02su7780kj6jpvdsuty20wds2nnq73qjds6qkh4aew'
)
$seraphPublicKeys = @(
    'age1pq1qzwm323ck0tw4ryggpr2r9rmt9rpa96u0dx8kkpuc2rcf9d6meass9c8kyypr0vzxjqzhgnqqwvfuzkp9695qqelyss4jf5h9vg3t2fhdmxt30pc66t3vz4u943qmlv6rpg5s2837ah50vdartjxy7l25glgz4qxdyz94qsc94jzuqp2z92fvmems7evvv38j7dcrkghqgptzgqn6svcy9pxek467vx9vsd04tlmrqv5pq9c6t5gvevhflawvn4w5ajjszr4x2wv808rqlsjvqfuq3df3mxd9mtvavnxc8z559hgpd725vvqtffys5xq8dmnqny5yfe4wqyvhjevzewp98ryznr8aj4vdqvttppjsaletj05s3dnqg4prkr25j5q93gcnl7zjjaa2k5rfy57r0scykw3w6qfhwnlcqalkqkpve6tt47m8c7uknyjz92txj204qwv70zeecyd2kjrmr98pyr59taupj4v4t4wtvamlryyv5euyajf6l6kd9l6pr246el9v4msz42xzc26g4udhx8ygauyszmxpp94kthcwaxmvzstqkmse769v644xpwcfjkrsgp0lqtg54pmsze442tpfnuff8fmg5e79p9apyj47z4v9a7kwj0txclercdqehqkmcg3fvvz2rxuswundfphp36fn6smthv299gn2sjafgatt3m9cveggfj3ysrdsg2ekd4mms485cqp9jwague2uyzk6p4gx6suujap8atgv354sxd545m92y4k7zlcyrsjvkc0g3v9jzz38fd6un3tgmmtqzumm9qyekkdfharyg75ec8942ajrjvul9dfhznzuvzvgqp52esfc0pqaef23m5zch6nfe5ljeuttwyzlszprxncpmypdkf5klyjxfn7r5f0xs6s6n5qnqxe38rce2kapj33665p7rtxtskxe0ed67c6qwnp6jexuyryt5lmrj0ckptmalx8063rkfmrrqql5qxxg9derpy8gprmgvjh30ylnnfm77hpdmy25d4zj5sf9zkwsaesdsnn06vs6x7grt53pwlfzs6n8geaygpn4hwpznzrcmtzwg2klxgagv3x6u9jkwttjtwvtnyzj9kqv9gf4kthm4ah3g62qn82cx2fvcc6mjct6zdfcgdcr9a7gzp5vfqkyqjrvhsqjk6a5tfckeqyr5zrcqz4sdmht234evy96dxn9f96gkxgvsvcc8h8z4e6g5c6rvzvwzfneucvh9qqwnvu0yuvt9wv4dreq4ugw24qqk42wcaaww7yqd5zxqxhwr723we7jqq2ek3rdncfz5prtp4lsnf8q5g0tx3zhepgzyw8grehr3w2svaa3p4hkaqyzq0rqdwusc06vxrt3ec50zcj8pz9z9vunwq4d3pjr9z8eqggcedtrym9dy0398xy5pdv7qqq000kxxhrclgw5cwstc6ag52j57g32jzcg4zf3w9pq2ujtevn42cc90yeeg703y485xz6fupyrxjecyfm2ws2yur3mexrur5fnskmc8m65lj9qcnh4z7pacdzvk3jqtk5srw4axa0pdeyjxtfd2q2wcq8g4q9hy42mqtes5y6sjf60n0uejv4l9enf4p2khykq6nrqfsjd2amykwwpmr9pffcvwt9847sqdsw9xp704tj2v3hejmf9z53x6dkyq9p6wt3mcrfdjt5kpyf2mpyx69dsctprzrs253zx0tlevzdy9l2e093wugkmlmqwf4fylp97xzyrwsj459rvad2jn6wsv6j0zqq08qc5sujedvvccuyclaave633vfenjnhk2tc92el39w55g355nedh2quxzzx5ekmcy7gqj4vdum6gghyrst4wg7qnxcvc0hh03h6d55xyl5avt7rk3htd5jwuwhsmau2jz3khlamakxcjyk87z0r9ckpnlh0'
)

# Recipients of a committed SOPS file, from either metadata layout, plus its key group count.
function Get-CommittedSopsRecipients {
    param([Parameter(Mandatory)][string]$Path)
    $groups = [int](& yq '(.sops.key_groups // []) | length' $Path)
    $recipients = @(& yq '[(.sops.age // [])[], (.sops.key_groups // [])[].age[]?] | .[].recipient' $Path | Where-Object { $_ } | Select-Object -Unique)
    return [PSCustomObject]@{ Groups = $groups; Recipients = $recipients }
}

function Test-SameKeySet {
    param([string[]]$Actual, [string[]]$Expected)
    return ($Actual.Count -eq $Expected.Count) -and (@($Actual | Where-Object { $_ -notin $Expected }).Count -eq 0)
}

$script:Passed = 0
$script:Failed = 0

function Assert-Condition {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if ($Condition) {
        $script:Passed++
        Write-Output "  PASS: $Message"
    } else {
        $script:Failed++
        throw "FAIL: $Message"
    }
}

function Invoke-TestSection {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    Write-Output "`n=== $Name ==="
    & $Body
}

function New-EphemeralAgeKeyPair {
    # Classic keys: released fnox (<= 1.51.0) cannot decrypt with post-quantum identities.
    $output = & age-keygen -pq=false 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "age-keygen failed: $($output -join "`n")"
    }
    $text = $output -join "`n"
    $pubMatch = [regex]::Match($text, '(?m)^#\s*public key:\s*(age1[a-z0-9]+)\s*$')
    $secMatch = [regex]::Match($text, '(?m)^(AGE-SECRET-KEY-1[A-Z0-9]+)\s*$')
    if (-not $pubMatch.Success -or -not $secMatch.Success) {
        throw 'Failed to parse age-keygen output.'
    }
    return [PSCustomObject]@{
        PublicKey = $pubMatch.Groups[1].Value
        SecretKey = $secMatch.Groups[1].Value
    }
}

function Clear-PersonaEnvVars {
    $names = @(
        'PERSONA',
        'PERSONA_BACKEND',
        'PERSONA_SECRET_BACKEND',
        'PERSONA_OS_OVERRIDE',
        'PERSONA_SKIP_KEYCHAIN',
        'PERSONA_INTERACTIVE',
        'PERSONA_KEY_PROVIDER',
        'PERSONA_KEY_REF',
        'PERSONA_OP_VAULT',
        'PERSONA_BW_CLIENT',
        'PERSONA_GOPASS_MOUNT',
        'SOPS_AGE_KEY',
        'SOPS_AGE_KEY_FILE',
        'SOPS_AGE_KEY_CMD',
        'FNOX_AGE_KEY',
        'FNOX_AGE_KEY_FILE',
        'FNOX_AGE_IDENTITY',
        'FNOX_PROFILE',
        'MISE_GLOBAL_CONFIG_FILE',
        'MISE_ENV',
        'MISE_AUTO_ENV',
        'SSH_AUTH_SOCK',
        'PERSONA_WSL_SSH_RELAY'
    )
    foreach ($name in $names) {
        Remove-Item -Path "Env:\$name" -ErrorAction SilentlyContinue
    }
}

function Get-FileSnapshot {
    param([string[]]$Paths)
    $map = @{}
    foreach ($p in $Paths) {
        if (Test-Path -LiteralPath $p) {
            $item = Get-Item -LiteralPath $p -Force
            $map[$p] = "$($item.Length)|$($item.LastWriteTimeUtc.Ticks)"
        } else {
            $map[$p] = 'ABSENT'
        }
    }
    return $map
}

function Write-IsolatedMiseConfig {
    param(
        [Parameter(Mandatory)][string]$SourceConfig,
        [Parameter(Mandatory)][string]$TargetConfig,
        [Parameter(Mandatory)][string]$IsolatedHome,
        [Parameter(Mandatory)][string]$IsolatedDotfiles
    )
    $homePosix = $IsolatedHome.Replace('\', '/')
    $dotfilesPosix = $IsolatedDotfiles.Replace('\', '/')

    $raw = Get-Content -LiteralPath $SourceConfig -Raw
    # Expand shorthand `"~/rel" = {}` entries to explicit `source = "$dotfilesPosix/rel"`
    # because mise computes implicit dotfiles.root paths relative to Windows' real
    # SHGetKnownFolderPath(FOLDERID_Profile) home directory.
    $rewritten = [regex]::Replace(
        $raw,
        '(?m)^"~/([^"]+)"\s*=\s*\{\s*\}$',
        { param($m) "`"$homePosix/$($m.Groups[1].Value)`" = { source = `"$dotfilesPosix/$($m.Groups[1].Value)`" }" }
    )
    # Replace ~/dotfiles first, then any remaining ~/ paths.
    $rewritten = $rewritten.Replace('~/dotfiles', $dotfilesPosix).Replace('~/', "$homePosix/")
    Set-Content -LiteralPath $TargetConfig -Value $rewritten -Encoding utf8NoBOM

    # Assert ZERO ~/ paths remain in the isolated config (Windows Rust SHGetKnownFolderPath guard).
    $tildeHits = Select-String -LiteralPath $TargetConfig -Pattern '~/' -AllMatches
    Assert-Condition -Condition ($null -eq $tildeHits -or $tildeHits.Count -eq 0) -Message "Zero ~/ paths remain in isolated mise config ($TargetConfig)"
}

function Invoke-IsolatedMise {
    param(
        [Parameter(Mandatory)][string]$WorkDir,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    Push-Location -LiteralPath $WorkDir
    try {
        $output = & mise @Arguments 2>&1
        return [PSCustomObject]@{
            ExitCode = $LASTEXITCODE
            Output   = ($output -join "`n")
        }
    } finally {
        Pop-Location
    }
}

# Save original environment variables so we restore everything cleanly in finally.
$trackedEnvVars = @(
    'PERSONA', 'PERSONA_BACKEND', 'PERSONA_SECRET_BACKEND', 'PERSONA_HOME', 'PERSONA_DOTFILES_DIR',
    'PERSONA_OS_OVERRIDE', 'PERSONA_SKIP_KEYCHAIN', 'PERSONA_ADMIN_AGE_KEY', 'PERSONA_KEYCHAIN_SERVICE',
    'PERSONA_KEYCHAIN_ACCOUNT', 'PERSONA_KEY_PROVIDER', 'PERSONA_KEY_REF', 'PERSONA_OP_VAULT',
    'PERSONA_BW_CLIENT', 'PERSONA_GOPASS_MOUNT', 'SOPS_AGE_KEY', 'SOPS_AGE_KEY_FILE', 'SOPS_AGE_KEY_CMD', 'FNOX_AGE_KEY',
    'FNOX_AGE_KEY_FILE', 'FNOX_AGE_IDENTITY', 'FNOX_PROFILE', 'FNOX_CONFIG_DIR', 'MISE_CONFIG_DIR', 'MISE_STATE_DIR',
    'MISE_CACHE_DIR', 'MISE_GLOBAL_CONFIG_ROOT', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_ENV', 'MISE_AUTO_ENV',
    'MISE_AUTO_INSTALL', 'SSH_AUTH_SOCK', 'PERSONA_WSL_SSH_RELAY',
    'PERSONA_INTERACTIVE', 'PERSONA_NONINTERACTIVE', 'PERSONA_KEYCHAIN_TOUCH_ID', 'PATH'
)
$savedEnv = @{}
foreach ($name in $trackedEnvVars) {
    $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

$realHomeGuardPaths = @(
    (Join-Path $HOME '.gitconfig.machine'),
    (Join-Path $HOME '.ssh/allowed_signers'),
    (Join-Path $HOME '.ssh/authorized_keys'),
    (Join-Path $HOME '.ssh/config.persona')
)
$realHomeBefore = Get-FileSnapshot -Paths $realHomeGuardPaths

$testId = [Guid]::NewGuid().ToString('N').Substring(0, 12)
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-persona-test-$testId"
$testHome = Join-Path $testRoot 'home'
$testDotfiles = Join-Path $testHome 'dotfiles'
$testMiseConfig = Join-Path $testHome '.config/mise'
$testFnoxConfig = Join-Path $testHome '.config/fnox'
$testMiseState = Join-Path $testRoot 'mise-state'
$testMiseCache = Join-Path $testRoot 'mise-cache'
$testWorkDir = Join-Path $testRoot 'work'
$testKeychainService = "fnox-persona-test-$testId"

try {
    New-Item -ItemType Directory -Path $testHome, $testDotfiles, $testMiseConfig, (Join-Path $testMiseConfig 'conf.d'), $testFnoxConfig, $testMiseState, $testMiseCache, $testWorkDir -Force | Out-Null

    # Copy minimal repository files needed by [dotfiles] and persona bootstrap into $testDotfiles
    foreach ($relFile in @(
            '.zshrc', '.zprofile', '.bashrc', '.bash_aliases', '.inputrc', 'starship.toml',
            '.config/fnox/config.toml',
            '.config/fnox/backends/1password.toml',
            '.config/fnox/backends/bitwarden.toml',
            '.config/fnox/backends/gopass.toml',
            '.config/fnox/backends/local.toml',
            '.config/mise/backends/mise.backend-1password.toml',
            '.config/mise/backends/mise.backend-bitwarden.toml',
            '.config/mise/backends/mise.backend-gopass.toml',
            '.config/mise/backends/mise.backend-local.toml',
            '.config/mise/config.macos.toml',
            '.config/mise/config.linux.toml',
            '.config/mise/config.coder.toml',
            'git/gitconfig',
            'git/gitconfig.local.tera',
            'git/gitconfig.darwin',
            'git/gitconfig.linux',
            'git/gitconfig.windows',
            'git/gitconfig.wsl',
            'git/gitconfig.coder',
            'ssh/config'
        )) {
        $src = Join-Path $repoRoot $relFile
        $dst = Join-Path $testDotfiles $relFile
        New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst -Force
    }
    foreach ($relDir in @('powershell', '.apm', '.config/mise/scripts', '.config/mise/tasks')) {
        $srcDir = Join-Path $repoRoot $relDir
        $dstDir = Join-Path $testDotfiles $relDir
        if (Test-Path -LiteralPath $srcDir) {
            Copy-Item -LiteralPath $srcDir -Destination $dstDir -Recurse -Force
        }
    }
    New-Item -ItemType Directory -Path (Join-Path $testDotfiles 'personas') -Force | Out-Null

    # Rewrite ~/dotfiles paths in copied git/gitconfig and gitconfig.local.tera so git resolves fully inside $testRoot.
    $testDotfilesPosix = $testDotfiles.Replace('\', '/')
    $testHomePosix = $testHome.Replace('\', '/')
    foreach ($gitRel in @('git/gitconfig', 'git/gitconfig.local.tera', 'git/gitconfig.coder')) {
        $gp = Join-Path $testDotfiles $gitRel
        $gc = (Get-Content -LiteralPath $gp -Raw).Replace('~/dotfiles', $testDotfilesPosix).Replace('~/', "$testHomePosix/")
        Set-Content -LiteralPath $gp -Value $gc -Encoding utf8NoBOM
    }

    # Write isolated mise config.toml (both inside $testDotfiles and $testMiseConfig) with ZERO ~/ paths.
    $isolatedRepoConfig = Join-Path $testDotfiles '.config/mise/config.toml'
    Write-IsolatedMiseConfig -SourceConfig (Join-Path $repoRoot '.config/mise/config.toml') -TargetConfig $isolatedRepoConfig -IsolatedHome $testHome -IsolatedDotfiles $testDotfiles
    # Pre-create ~/.config/mise/config.toml exactly as the [dotfiles] entry deploys
    # it (a symlink to the repo copy). mise refuses to replace a regular file with
    # a dotfiles link, so a plain copy here makes `mise bootstrap` fail.
    $testMiseConfigFile = Join-Path $testMiseConfig 'config.toml'
    if ($IsWindows) {
        Copy-Item -LiteralPath $isolatedRepoConfig -Destination $testMiseConfigFile -Force
    } else {
        New-Item -ItemType SymbolicLink -Path $testMiseConfigFile -Target $isolatedRepoConfig -Force | Out-Null
    }

    # Verify zero ~/ paths in isolated fnox config too.
    $fnoxBaseText = Get-Content -LiteralPath (Join-Path $testDotfiles '.config/fnox/config.toml') -Raw
    Assert-Condition -Condition (-not $fnoxBaseText.Contains('~/')) -Message 'Zero ~/ paths in base .config/fnox/config.toml'

    # Configure isolated environment
    Clear-PersonaEnvVars
    $env:MISE_CONFIG_DIR = $testMiseConfig
    $env:MISE_STATE_DIR = $testMiseState
    $env:MISE_CACHE_DIR = $testMiseCache
    $env:MISE_GLOBAL_CONFIG_ROOT = $testHome
    $env:MISE_AUTO_INSTALL = 'false'
    $env:FNOX_CONFIG_DIR = $testFnoxConfig
    $env:PERSONA_HOME = $testHome
    $env:PERSONA_DOTFILES_DIR = $testDotfiles
    $env:PERSONA_KEYCHAIN_SERVICE = $testKeychainService
    $env:PERSONA_KEYCHAIN_ACCOUNT = 'age-key'
    # Never prompt for a key source, and never use Touch ID (it would block on
    # a biometric dialog) unless a test opts in explicitly.
    $env:PERSONA_NONINTERACTIVE = '1'
    $env:PERSONA_KEYCHAIN_TOUCH_ID = '0'

    # Trust isolated mise configs (including conf.d/backends target files)
    $configsToTrust = @(Get-Item -LiteralPath (Join-Path $testMiseConfig 'config.toml')) +
        @(Get-ChildItem -LiteralPath (Join-Path $testDotfiles '.config/mise/backends') -Filter 'mise.backend-*.toml' -File)
    foreach ($cfg in $configsToTrust) {
        $trustRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('trust', '--quiet', $cfg.FullName)
        Assert-Condition -Condition ($trustRes.ExitCode -eq 0) -Message "Trusted isolated config $($cfg.Name)"
    }

    # Run all test sections from $testWorkDir so mise shims (yq, sops, fnox, age)
    # never walk up into the host repository's mise.toml under our isolated MISE_STATE_DIR.
    Push-Location -LiteralPath $testWorkDir
    try {

    # -------------------------------------------------------------------------
    # Test 1: Committed repository invariants
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '1. Repository invariants & recipient policy on committed personas' -Body {
        $sopsYaml = Get-Content -LiteralPath (Join-Path $repoRoot '.sops.yaml') -Raw
        Assert-Condition -Condition ($sopsYaml -match 'neo\\\.yaml' -and $sopsYaml -match 'commander-lock\\\.yaml' -and $sopsYaml -match 'seraph\\\.yaml') -Message '.sops.yaml has per-persona creation rules for neo, commander-lock and seraph'

        $expectedRecipients = [ordered]@{
            'personas/neo.yaml'                = $adminPublicKeys
            'personas/neo.apm.yaml'            = $adminPublicKeys
            'personas/commander-lock.yaml'     = @($adminPublicKeys) + $commanderLockPublicKeys
            'personas/commander-lock.apm.yaml' = @($adminPublicKeys) + $commanderLockPublicKeys
            'personas/seraph.yaml'             = @($adminPublicKeys) + $seraphPublicKeys
            'personas/seraph.apm.yaml'         = @($adminPublicKeys) + $seraphPublicKeys
        }
        foreach ($rel in $expectedRecipients.Keys) {
            $meta = Get-CommittedSopsRecipients -Path (Join-Path $repoRoot $rel)
            Assert-Condition -Condition ($meta.Groups -le 1) -Message "Committed $rel uses a single SOPS key group (any one recipient key decrypts; no Shamir threshold)"
            Assert-Condition -Condition (Test-SameKeySet -Actual $meta.Recipients -Expected $expectedRecipients[$rel]) -Message "Committed $rel authorizes ONLY its expected age keys"
        }

        $tplText = Get-Content -LiteralPath (Join-Path $repoRoot 'personas/_template.yaml') -Raw
        foreach ($b in @('1password', 'bitwarden', 'gopass', 'local')) {
            Assert-Condition -Condition ($tplText -match "secret_backend:\s*$b") -Message "personas/_template.yaml documents '$b' backend"
        }

        $fnoxCfg = Get-Content -LiteralPath (Join-Path $repoRoot '.config/fnox/config.toml') -Raw
        Assert-Condition -Condition ($fnoxCfg -match '\[audit\]' -and $fnoxCfg -match 'enabled\s*=\s*true') -Message '.config/fnox/config.toml preserves [audit]'
        Assert-Condition -Condition ($fnoxCfg -match 'idle_timeout\s*=\s*"8h"' -and $fnoxCfg -match 'cache_ttl\s*=\s*"30m"' -and $fnoxCfg -match 'max_cache_ttl\s*=\s*"4h"') -Message '.config/fnox/config.toml preserves daemon TTLs'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $repoRoot '.config/fnox/README.md')) -Message '.config/fnox/README.md is preserved'
        $defaultApmDeps = & yq '.dependencies.apm | length' (Join-Path $repoRoot '.apm/apm.yml')
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $defaultApmDeps -eq '0') -Message '.apm/apm.yml (the default APM user manifest) lists no dependencies'
        $neoApmEncrypted = Join-Path $repoRoot 'personas/neo.apm.yaml'
        Assert-Condition -Condition (Test-Path -LiteralPath $neoApmEncrypted -PathType Leaf) -Message 'personas/neo.apm.yaml exists'
        $neoApmText = Get-Content -LiteralPath $neoApmEncrypted -Raw
        Assert-Condition -Condition ($neoApmText -match 'ENC\[AES256_GCM' -and $neoApmText -notmatch '~/dotfiles') -Message 'personas/neo.apm.yaml is encrypted (no package path in plaintext)'
        Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $repoRoot 'personas/neo.apm.yml'))) -Message 'No plaintext personas/neo.apm.yml is committed'
        $sopsYamlText = Get-Content -LiteralPath (Join-Path $repoRoot '.sops.yaml') -Raw
        Assert-Condition -Condition ($sopsYamlText -match 'neo\\\.apm\\\.yaml' -and $sopsYamlText -match 'commander-lock\\\.apm\\\.yaml' -and $sopsYamlText -match 'seraph\\\.apm\\\.yaml') -Message '.sops.yaml has per-persona rules for the encrypted APM manifests'

        $macosCfg = Get-Content -LiteralPath (Join-Path $repoRoot '.config/mise/config.macos.toml') -Raw
        Assert-Condition -Condition ($macosCfg -notmatch '(?m)^\s*SSH_AUTH_SOCK\s*=' -and $macosCfg -notmatch '1Password/ssh/agent\.toml' -and $macosCfg -notmatch 'config\.macos\.toml') -Message '.config/mise/config.macos.toml has no hardcoded 1Password / SSH_AUTH_SOCK / fnox overrides'

        $linuxCfg = Get-Content -LiteralPath (Join-Path $repoRoot '.config/mise/config.linux.toml') -Raw
        Assert-Condition -Condition ($linuxCfg -notmatch '"~/.ssh"\s*=.*symlink-each') -Message '.config/mise/config.linux.toml does not symlink-each ~/.ssh'

        $setupPs1 = Get-Content -LiteralPath (Join-Path $repoRoot 'setup/setup.ps1') -Raw
        Assert-Condition -Condition ($setupPs1 -match "SetEnvironmentVariable\('MISE_CONFIG_DIR'" -and $setupPs1 -notmatch "SetEnvironmentVariable\('MISE_GLOBAL_CONFIG_FILE'") -Message 'setup/setup.ps1 uses MISE_CONFIG_DIR fallback instead of MISE_GLOBAL_CONFIG_FILE'
        Assert-Condition -Condition ($setupPs1 -match 'Move-Item -LiteralPath \$MiseConfigHome -Destination \$MiseBackup') -Message 'setup/setup.ps1 backs up existing ~/.config/mise before junctioning'
        foreach ($scriptRel in @('install.sh', 'setup/setup-macos.sh', 'setup/setup.ps1')) {
            $sc = Get-Content -LiteralPath (Join-Path $repoRoot $scriptRel) -Raw
            Assert-Condition -Condition ($sc -notmatch 'ensure_age_key' -and $sc -notmatch 'age-keygen') -Message "$scriptRel never generates private age keys inside ~/.config/mise"
        }

        # Verify mise backends use Renovate-compatible mise.backend-*.toml naming inside .config/mise/backends/
        foreach ($b in @('1password', 'bitwarden', 'gopass', 'local')) {
            $bPath = Join-Path $repoRoot ".config/mise/backends/mise.backend-$b.toml"
            Assert-Condition -Condition (Test-Path -LiteralPath $bPath) -Message ".config/mise/backends/mise.backend-$b.toml exists (Renovate **/mise{,.*}.toml compatible)"
        }

        # Verify persona file tasks exist as dedicated PowerShell scripts with shebang + #MISE header
        foreach ($t in @('apply', 'reset', 'status')) {
            $tPath = Join-Path $repoRoot ".config/mise/tasks/persona/$t.ps1"
            Assert-Condition -Condition (Test-Path -LiteralPath $tPath) -Message ".config/mise/tasks/persona/$t.ps1 exists"
            $tHead = (Get-Content -LiteralPath $tPath -TotalCount 3) -join "`n"
            Assert-Condition -Condition ($tHead -match '^#!/usr/bin/env pwsh' -and $tHead -match '#MISE description=') -Message ".config/mise/tasks/persona/$t.ps1 has pwsh shebang and #MISE description"
        }
        Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $repoRoot '.config/mise/tasks/persona/keychain.ps1'))) -Message 'persona:keychain was folded into persona:apply (no keychain.ps1)'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $repoRoot '.config/mise/scripts/helpers.ps1')) -Message '.config/mise/scripts/helpers.ps1 (shared persona helpers) exists'
        $applyHead = (Get-Content -LiteralPath (Join-Path $repoRoot '.config/mise/tasks/persona/apply.ps1') -TotalCount 4) -join "`n"
        Assert-Condition -Condition ($applyHead -match '#MISE raw=true') -Message 'persona:apply runs raw so it can prompt for a key source'

        # `fnox activate pwsh` defines a `fnox` function that cannot take pipeline
        # input; Invoke-FnoxIsolated must bypass it (piping the key into `fnox set`).
        $shadowOut = & pwsh -NoProfile -Command @"
. '$((Join-Path $repoRoot '.config/mise/scripts/helpers.ps1').Replace("'", "''"))'
function fnox { [CmdletBinding()] param([Parameter(ValueFromRemainingArguments = `$true)][string[]]`$arguments) throw 'shadow fnox function was called' }
'piped-value' | Invoke-FnoxIsolated --version | Out-Null
"exit=`$LASTEXITCODE"
"@ 2>&1
        Assert-Condition -Condition ((($shadowOut | Out-String) -match 'exit=0') -and (($shadowOut | Out-String) -notmatch 'shadow fnox|cannot be bound')) -Message "Invoke-FnoxIsolated pipes into the fnox executable even when a profile defines a fnox function ($(($shadowOut | Out-String).Trim()))"

        # Plaintext header: .sops.yaml leaves persona/secret_backend/secret_key unencrypted
        $unencryptedRule = '^(persona|secret_backend|secret_key)$'
        $sopsRules = @(& yq -o=json '.creation_rules' (Join-Path $repoRoot '.sops.yaml') | ConvertFrom-Json)
        foreach ($name in @('neo', 'commander-lock', 'seraph')) {
            $rule = $sopsRules | Where-Object { $_.path_regex -and $_.path_regex -match [regex]::Escape($name) } | Select-Object -First 1
            Assert-Condition -Condition ($rule -and $rule.unencrypted_regex -eq $unencryptedRule) -Message ".sops.yaml rule for $name keeps persona/secret_backend/secret_key in plaintext"
            $committed = Join-Path $repoRoot "personas/$name.yaml"
            $hdr = & yq -o=json '{"persona": .persona, "secret_backend": .secret_backend, "secret_key": .secret_key, "git_name": .git.name, "regex": .sops.unencrypted_regex}' $committed | ConvertFrom-Json
            Assert-Condition -Condition ($hdr.regex -eq $unencryptedRule -and $hdr.persona -eq $name -and $hdr.secret_backend -notlike 'ENC*' -and $hdr.secret_key -and $hdr.secret_key -notlike 'ENC*') -Message "Committed personas/$name.yaml has a plaintext persona/secret_backend/secret_key header"
            Assert-Condition -Condition ([string]$hdr.git_name -like 'ENC*') -Message "Committed personas/$name.yaml keeps everything else (git.name) encrypted"
        }
        Assert-Condition -Condition ($tplText -match '(?m)^secret_key:') -Message 'personas/_template.yaml documents secret_key'
    }

    # -------------------------------------------------------------------------
    # Test 2: Base bootstrap without PERSONA
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '2. Base bootstrap without PERSONA' -Body {
        Clear-PersonaEnvVars
        $res = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('bootstrap', '--only', 'dotfiles,task', '--yes')
        Assert-Condition -Condition ($res.ExitCode -eq 0) -Message "Base bootstrap succeeds without PERSONA (output: $($res.Output.Trim()))"
        Assert-Condition -Condition ($res.Output -match 'No PERSONA selected') -Message 'Bootstrap task logs clean base completion without PERSONA'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testHome '.gitconfig')) -Message '~/.gitconfig seeded by create_if_missing'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testHome '.gitconfig.local')) -Message '~/.gitconfig.local rendered from template'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testHome '.ssh/config')) -Message '~/.ssh/config created by mise Include edits'

        $sshCfg = Get-Content -LiteralPath (Join-Path $testHome '.ssh/config') -Raw
        Assert-Condition -Condition ($sshCfg -match '(?m)^Include .+/\.ssh/config\.persona$' -and $sshCfg -match '>>> mise:shared >>>') -Message '~/.ssh/config contains prepended persona Include and managed shared block'

        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testFnoxConfig 'config.toml')) -Message '~/.config/fnox/config.toml deployed'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testFnoxConfig 'config.local.toml')) -Message '~/.config/fnox/config.local.toml seeded cleanly'
        $fnoxCheck = & fnox --no-daemon -c (Join-Path $testFnoxConfig 'config.toml') config-files 2>&1
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message "fnox config-files succeeds cleanly after base bootstrap ($($fnoxCheck -join '; '))"

        $baseApmManifest = Get-Item -LiteralPath (Join-Path $testHome '.apm/apm.yml') -Force
        Assert-Condition -Condition (-not $baseApmManifest.LinkType -and (Get-FileHash -LiteralPath $baseApmManifest.FullName).Hash -eq (Get-FileHash -LiteralPath (Join-Path $testDotfiles '.apm/apm.yml')).Hash) -Message '~/.apm/apm.yml is a copy of the empty default manifest without PERSONA'
        Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $testHome '.gitconfig.machine'))) -Message 'No ~/.gitconfig.machine generated without PERSONA'
        Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml'))) -Message 'No persona local fragment generated without PERSONA'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testMiseConfig 'conf.d/backends/mise.backend-1password.toml')) -Message '~/.config/mise/conf.d/backends deployed by base bootstrap'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testMiseConfig 'tasks/persona/apply.ps1')) -Message '~/.config/mise/tasks/persona/*.ps1 deployed by base bootstrap'

        # Verify base bootstrap does NOT load any backend-*.toml layer when no persona is selected
        $baseEnvOut = (Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('env', '--json')).Output
        Assert-Condition -Condition ($baseEnvOut -notmatch 'PERSONA_SECRET_BACKEND') -Message 'Base bootstrap does not load any mise.backend-*.toml without miserc.local.toml'
    }

    # Generate ephemeral test keypairs for live SOPS+age tests
    $ephemeralAdmin = New-EphemeralAgeKeyPair
    $ephemeralLock = New-EphemeralAgeKeyPair
    $ephemeralMorpheus = New-EphemeralAgeKeyPair
    $ephemeralTrinity = New-EphemeralAgeKeyPair
    $ephemeralOracle = New-EphemeralAgeKeyPair

    $testSopsConfig = Join-Path $testDotfiles '.sops.yaml'
    @"
creation_rules:
  - path_regex: (^|[/\\])personas[/\\]neo\.yaml$
    unencrypted_regex: ^(persona|secret_backend|secret_key)$
    key_groups:
      - age:
          - $($ephemeralAdmin.PublicKey)
  - path_regex: (^|[/\\])personas[/\\]neo\.apm\.yaml$
    key_groups:
      - age:
          - $($ephemeralAdmin.PublicKey)
  - path_regex: (^|[/\\])personas[/\\]commander-lock\.yaml$
    unencrypted_regex: ^(persona|secret_backend|secret_key)$
    key_groups:
      - age:
          - $($ephemeralLock.PublicKey)
          - $($ephemeralAdmin.PublicKey)
  - path_regex: (^|[/\\])personas[/\\]morpheus\.yaml$
    unencrypted_regex: ^(persona|secret_backend|secret_key)$
    key_groups:
      - age:
          - $($ephemeralMorpheus.PublicKey)
          - $($ephemeralAdmin.PublicKey)
  - path_regex: (^|[/\\])personas[/\\]trinity\.yaml$
    unencrypted_regex: ^(persona|secret_backend|secret_key)$
    key_groups:
      - age:
          - $($ephemeralTrinity.PublicKey)
          - $($ephemeralAdmin.PublicKey)
  - path_regex: (^|[/\\])personas[/\\]the-oracle\.yaml$
    unencrypted_regex: ^(persona|secret_backend|secret_key)$
    key_groups:
      - age:
          - $($ephemeralOracle.PublicKey)
          - $($ephemeralAdmin.PublicKey)
"@ | Set-Content -LiteralPath $testSopsConfig -Encoding utf8NoBOM

    # Helper to encrypt a test persona fixture with the test .sops.yaml
    function New-EncryptedTestPersona {
        param(
            [Parameter(Mandatory)][string]$Name,
            [Parameter(Mandatory)][string]$YamlContent
        )
        $target = Join-Path $testDotfiles "personas/$Name.yaml"
        Set-Content -LiteralPath $target -Value $YamlContent -Encoding utf8NoBOM
        $encOut = & sops --config $testSopsConfig encrypt -i $target 2>&1
        if ($LASTEXITCODE -ne 0) { throw "sops encrypt failed for ${Name}: $($encOut -join "`n")" }
        return $target
    }

    $neoFixturePath = New-EncryptedTestPersona -Name 'neo' -YamlContent @"
persona: neo
secret_backend: 1password
secret_key: age.key/credential
age:
  public_keys:
    - $($ephemeralAdmin.PublicKey)
  key_source:
    provider: op
    value: age.key/credential
git:
  name: Thomas Anderson
  email: neo@matrix.example.com
  signing_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINeoPrimaryTestSigningKey000000000000000001
  extra:
    github:
      user: the-one
ssh:
  keys:
    - name: primary
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINeoPrimaryTestSigningKey000000000000000001
      signing: true
      authorized: true
    - name: secondary-host
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINeoSecondaryHostKey00000000000000000000002
      email: neo-ops@matrix.example.com
      signing: true
      authorized: true
      hosts:
        - git.zion.example.com
        - "*.zion.example.com"
      identity_file: $testHomePosix/.ssh/id_zion.pub
      identities_only: true
      user: git
backend:
  vault: Development
  ssh_agent_vaults:
    - Development
    - SharedInfra
fnox:
  default_provider: age
  providers:
    openbao-test:
      type: vault
      address: https://bao.matrix.example.com
  secrets:
    GITHUB_TOKEN:
      provider: op
      value: GitHub PAT/token
"@

    $lockFixturePath = New-EncryptedTestPersona -Name 'commander-lock' -YamlContent @"
persona: commander-lock
secret_backend: bitwarden
secret_key: age-key/password
age:
  public_keys:
    - $($ephemeralLock.PublicKey)
  key_source:
    provider: bitwarden
    value: age-key/password
git:
  name: Jason Lock
  email: lock@zion.example.com
  signing_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBef/oLvC9SFWX65y74T4H3TKhezFcRlg43hOkhk4iIo
ssh:
  keys:
    - name: primary
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBef/oLvC9SFWX65y74T4H3TKhezFcRlg43hOkhk4iIo
      signing: true
      authorized: true
backend:
  client: rbw
  folder: ZionOps
  profile: Defense
fnox:
  default_provider: age
"@

    $morpheusFixturePath = New-EncryptedTestPersona -Name 'morpheus' -YamlContent @"
persona: morpheus
secret_backend: gopass
secret_key: age/identity
age:
  public_keys:
    - $($ephemeralMorpheus.PublicKey)
  key_source:
    provider: gopass
    value: age/identity
git:
  name: Morpheus
  email: morpheus@nebuchadnezzar.example.com
  signing_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMorpheusTestSigningKey00000000000000000001
ssh:
  keys:
    - name: primary
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMorpheusTestSigningKey00000000000000000001
      signing: true
      authorized: true
      identity_file: $testHomePosix/.ssh/id_morpheus
backend:
  mount: ship-store
fnox:
  default_provider: age
"@

    $trinityFixturePath = New-EncryptedTestPersona -Name 'trinity' -YamlContent @"
persona: trinity
secret_backend: local
age:
  public_keys:
    - $($ephemeralTrinity.PublicKey)
git:
  name: Trinity
  email: trinity@nebuchadnezzar.example.com
  signing_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITrinityTestSigningKey000000000000000000001
ssh:
  keys:
    - name: primary
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITrinityTestSigningKey000000000000000000001
      signing: true
      authorized: true
      identity_file: $testHomePosix/.ssh/id_trinity
    - name: bastion
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITrinityBastionKey000000000000000000000002
      signing: false
      authorized: true
      hosts:
        - bastion.zion.example.com
      identity_file: $testHomePosix/.ssh/id_trinity_bastion
      identities_only: true
      user: ops
backend:
  ssh_dir: $testHomePosix/.ssh
fnox:
  default_provider: age
"@

    $env:PERSONA_ADMIN_AGE_KEY = $ephemeralAdmin.PublicKey

    # -------------------------------------------------------------------------
    # Test 3: Strict one-way recipient policy
    # -------------------------------------------------------------------------
    $apmMarkerPackage = 'owner/private-skills/skills/hidden-skill'
    $neoApmFixturePath = Join-Path $testDotfiles 'personas/neo.apm.yaml'
    @"
name: neo
version: 1.0.0
targets:
  - claude
dependencies:
  apm:
    - $apmMarkerPackage
  mcp: []
"@ | Set-Content -LiteralPath $neoApmFixturePath -Encoding utf8NoBOM
    $apmEncOut = & sops --config $testSopsConfig encrypt -i $neoApmFixturePath 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sops encrypt failed for neo.apm.yaml: $($apmEncOut -join "`n")" }

    Invoke-TestSection -Name '3. Strict one-way age recipient policy' -Body {
        Clear-PersonaEnvVars
        # Admin (neo) decrypts neo.yaml
        $env:SOPS_AGE_KEY = $ephemeralAdmin.SecretKey
        & sops -d $neoFixturePath 2>&1 | Out-Null
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message 'Admin key (neo) can decrypt personas/neo.yaml'

        # Admin (neo) decrypts commander-lock.yaml
        & sops -d $lockFixturePath 2>&1 | Out-Null
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message 'Admin key (neo) can decrypt personas/commander-lock.yaml'

        # Non-admin (commander-lock) decrypts commander-lock.yaml
        Remove-Item Env:\SOPS_AGE_KEY -ErrorAction SilentlyContinue
        $env:SOPS_AGE_KEY = $ephemeralLock.SecretKey
        & sops -d $lockFixturePath 2>&1 | Out-Null
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message 'commander-lock key can decrypt personas/commander-lock.yaml'

        # Non-admin (commander-lock) CANNOT decrypt neo.yaml
        & sops -d $neoFixturePath 2>&1 | Out-Null
        Assert-Condition -Condition ($LASTEXITCODE -ne 0) -Message 'commander-lock key is DENIED decryption of personas/neo.yaml (one-way authority)'

        # Admin (neo) can update commander-lock.yaml and commander-lock can still decrypt the update
        $env:SOPS_AGE_KEY = $ephemeralAdmin.SecretKey
        $lockUpdated = (& sops --config $testSopsConfig set $lockFixturePath '["git"]["name"]' '"Commander Jason Lock"' 2>&1) -join "`n"
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message "Admin key (neo) can update commander-lock.yaml via sops ($lockUpdated)"
        $env:SOPS_AGE_KEY = $ephemeralLock.SecretKey
        $lockDecryptedBySelf = (& sops -d $lockFixturePath 2>&1) -join "`n"
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $lockDecryptedBySelf -match 'Commander Jason Lock') -Message 'commander-lock key can decrypt file updated by admin (neo)'

        # Tampered neo.yaml containing an extra unauthorized recipient is rejected by persona:apply
        $tamperedNeo = Join-Path $testDotfiles 'personas/neo.yaml'
        $origNeoBytes = Get-Content -LiteralPath $tamperedNeo -Raw
        try {
            $tmpPlain = Join-Path $testRoot 'tampered-neo.yaml'
            "persona: neo`nsecret_backend: local`nage:`n  public_keys: [$($ephemeralAdmin.PublicKey)]`ngit:`n  name: X`n  email: x@x`nssh:`n  keys:`n    - public_key: ssh-ed25519 AAAA`n" | Set-Content -LiteralPath $tmpPlain -Encoding utf8NoBOM
            & sops encrypt --age "$($ephemeralAdmin.PublicKey),$($ephemeralLock.PublicKey)" $tmpPlain > $tamperedNeo
            $env:PERSONA = 'neo'
            $env:SOPS_AGE_KEY = $ephemeralAdmin.SecretKey
            $env:PERSONA_SKIP_KEYCHAIN = '1'
            $tamperRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            Assert-Condition -Condition ($tamperRes.ExitCode -ne 0 -and $tamperRes.Output -match 'Recipient policy violation') -Message 'persona:apply rejects tampered neo.yaml containing an extra recipient'
        } finally {
            Set-Content -LiteralPath $tamperedNeo -Value $origNeoBytes -Encoding utf8NoBOM
            Clear-PersonaEnvVars
        }

        $tamperedApm = Join-Path $testDotfiles 'personas/neo.apm.yaml'
        $origApmBytes = Get-Content -LiteralPath $tamperedApm -Raw
        try {
            $tmpApmPlain = Join-Path $testRoot 'tampered-neo.apm.yaml'
            "name: neo`nversion: 1.0.0`ndependencies:`n  apm: []`n" | Set-Content -LiteralPath $tmpApmPlain -Encoding utf8NoBOM
            & sops encrypt --age "$($ephemeralAdmin.PublicKey),$($ephemeralLock.PublicKey)" $tmpApmPlain > $tamperedApm
            $env:PERSONA = 'neo'
            $env:SOPS_AGE_KEY = $ephemeralAdmin.SecretKey
            $env:PERSONA_SKIP_KEYCHAIN = '1'
            $tamperApmRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            Assert-Condition -Condition ($tamperApmRes.ExitCode -ne 0 -and $tamperApmRes.Output -match '(?s)Recipient policy violation in.*neo\.apm\.yaml') -Message "persona:apply rejects a neo.apm.yaml with an extra recipient ($($tamperApmRes.Output.Trim()))"
        } finally {
            Set-Content -LiteralPath $tamperedApm -Value $origApmBytes -Encoding utf8NoBOM
            Clear-PersonaEnvVars
        }
    }

    # -------------------------------------------------------------------------
    # Test 4: 1password backend + OS keychain bootstrap + multi-SSH-key routing
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '4. 1Password backend, OS keychain bootstrap & multi-SSH-key routing' -Body {
        Clear-PersonaEnvVars
        $env:PERSONA = 'neo'
        $env:PERSONA_OS_OVERRIDE = 'macos'
        $env:SOPS_AGE_KEY = $ephemeralAdmin.SecretKey

        # Leftover link from an old [dotfiles] entry: agent.toml -> a tracked repo file.
        $opAgentPath = Join-Path $testHome '.config/1Password/ssh/agent.toml'
        $repoAgentCopy = Join-Path $testDotfiles '1password/agent.toml'
        New-Item -ItemType Directory -Path (Split-Path -Parent $opAgentPath), (Split-Path -Parent $repoAgentCopy) -Force | Out-Null
        Set-Content -LiteralPath $repoAgentCopy -Value "# tracked repo copy`n" -Encoding utf8NoBOM
        $canSymlink = $true
        try { New-Item -ItemType SymbolicLink -Path $opAgentPath -Target $repoAgentCopy -Force -ErrorAction Stop | Out-Null } catch { $canSymlink = $false }

        $res = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('bootstrap', '--only', 'dotfiles,task', '--yes')
        Assert-Condition -Condition ($res.ExitCode -eq 0) -Message "1Password bootstrap (macOS) succeeded ($($res.Output.Trim()))"
        if ($canSymlink) {
            Assert-Condition -Condition (-not (Get-Item -LiteralPath $opAgentPath -Force).LinkType) -Message 'persona:apply replaced the leftover agent.toml symlink with a real file'
            Assert-Condition -Condition ((Get-Content -LiteralPath $repoAgentCopy -Raw).Trim() -eq '# tracked repo copy') -Message 'persona:apply never wrote through the symlink into the repo copy'
        }

        # Git config resolution end-to-end
        $gitMachine = Get-Content -LiteralPath (Join-Path $testHome '.gitconfig.machine') -Raw
        Assert-Condition -Condition ($gitMachine -match 'name = Thomas Anderson' -and $gitMachine -match 'email = neo@matrix\.example\.com' -and $gitMachine -match '\[github\]') -Message '~/.gitconfig.machine generated with identity and git.extra'

        $gitEnvFile = Join-Path $testHome '.gitconfig'
        $resolvedName = & git config --file $gitEnvFile --includes user.name
        $resolvedEmail = & git config --file $gitEnvFile --includes user.email
        $resolvedProg = & git config --file $gitEnvFile --includes gpg.ssh.program
        $resolvedFmt = & git config --file $gitEnvFile --includes gpg.format
        $resolvedUseOnly = & git config --file $gitEnvFile --includes user.useConfigOnly
        Assert-Condition -Condition ($resolvedName -eq 'Thomas Anderson' -and $resolvedEmail -eq 'neo@matrix.example.com') -Message 'git config resolves persona name and email via ~/.gitconfig -> git/gitconfig -> ~/.gitconfig.machine'
        Assert-Condition -Condition ($resolvedFmt -eq 'ssh' -and $resolvedProg -eq 'ssh-keygen' -and $resolvedUseOnly -eq 'true') -Message 'git config enforces user.useConfigOnly=true, gpg.format=ssh, gpg.ssh.program=ssh-keygen'

        # SSH files & multi-key routing
        $allowedSigners = Get-Content -LiteralPath (Join-Path $testHome '.ssh/allowed_signers') -Raw
        Assert-Condition -Condition ($allowedSigners -match 'neo@matrix\.example\.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINeoPrimary' -and $allowedSigners -match 'neo-ops@matrix\.example\.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINeoSecondary') -Message '~/.ssh/allowed_signers includes multiple signing keys with per-key email'

        $authKeys = Get-Content -LiteralPath (Join-Path $testHome '.ssh/authorized_keys') -Raw
        Assert-Condition -Condition ($authKeys -match 'INeoPrimary' -and $authKeys -match 'INeoSecondary') -Message '~/.ssh/authorized_keys includes all authorized SSH public keys'

        $sshPersona = Get-Content -LiteralPath (Join-Path $testHome '.ssh/config.persona') -Raw
        Assert-Condition -Condition ($sshPersona -match 'Include .+/\.ssh/1Password/config' -and $sshPersona -match 'Host git\.zion\.example\.com \*\.zion\.example\.com' -and $sshPersona -match 'IdentityFile .+/\.ssh/id_zion\.pub' -and $sshPersona -match 'IdentitiesOnly yes' -and $sshPersona -match 'User git' -and $sshPersona -match 'Library/Group Containers/2BUA8C4S2C\.com\.1password/t/agent\.sock') -Message '~/.ssh/config.persona configures 1Password agent and per-host IdentityFile/IdentitiesOnly routing'

        # 1Password agent.toml
        $opAgentToml = Get-Content -LiteralPath (Join-Path $testHome '.config/1Password/ssh/agent.toml') -Raw
        Assert-Condition -Condition ($opAgentToml -match 'vault = "Development"' -and $opAgentToml -match 'vault = "SharedInfra"') -Message '~/.config/1Password/ssh/agent.toml generated with all configured vaults'

        # mise persona fragment + LaunchAgent + miserc.local.toml
        $misePersona = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($misePersona -match 'SSH_AUTH_SOCK\s*=.*2BUA8C4S2C\.com\.1password/t/agent\.sock' -and $misePersona -match '\[bootstrap\.macos\.launchd\.agents\.persona-ssh-agent\]' -and $misePersona -match '"/bin/launchctl"' -and $misePersona -notmatch 'PERSONA_WSL_SSH_RELAY') -Message 'The persona fragment sets macOS 1Password SSH_AUTH_SOCK and launchd agent'
        Assert-Condition -Condition ($misePersona -notmatch 'FNOX_PROFILE' -and $misePersona -match '\[dotfiles\]' -and $misePersona -match 'mode = "symlink"') -Message 'mise owns the persona file links without selecting a fnox profile'
        foreach ($linkName in @('config.local.toml', 'config.global.toml', 'backend.local.toml')) {
            Assert-Condition -Condition ((Get-Item -LiteralPath (Join-Path $testFnoxConfig $linkName)).LinkType -eq 'SymbolicLink') -Message "mise created a real $linkName symlink"
        }
        $apmPersonaManifest = Get-Item -LiteralPath (Join-Path $testHome '.apm/apm.yml') -Force
        $apmStagedFile = Get-Item -LiteralPath (Join-Path $testHome '.config/apm/persona.apm.yml') -Force
        $apmManifestText = Get-Content -LiteralPath $apmPersonaManifest.FullName -Raw
        Assert-Condition -Condition (-not $apmPersonaManifest.LinkType -and $apmManifestText.StartsWith('# Generated by mise persona:apply (neo)') -and $apmManifestText.Contains($apmMarkerPackage)) -Message 'persona:apply decrypts personas/neo.apm.yaml into ~/.apm/apm.yml (a copy: apm compile -g rejects a symlink)'
        Assert-Condition -Condition ((Get-FileHash -LiteralPath $apmPersonaManifest.FullName).Hash -eq (Get-FileHash -LiteralPath $apmStagedFile.FullName).Hash) -Message '~/.apm/apm.yml is a copy of the staged ~/.config/apm/persona.apm.yml'
        Assert-Condition -Condition (-not (Get-Content -LiteralPath (Join-Path $testDotfiles 'personas/neo.apm.yaml') -Raw).Contains($apmMarkerPackage)) -Message 'The committed personas/neo.apm.yaml never holds the package list in plaintext'
        if (-not $IsWindows) {
            Assert-Condition -Condition ($apmStagedFile.UnixMode -eq '-rw-------') -Message 'The staged decrypted APM manifest is readable only by its owner'
        }
        Assert-Condition -Condition ($misePersona -match '\.apm/apm\.yml"\s*=\s*\{ source = ".*\.config/apm/persona\.apm\.yml", mode = "copy"') -Message 'The persona fragment declares the APM manifest copy from the staged file'
        $neoStore = Join-Path $testDotfiles 'personas/neo.fnox.toml'
        $neoProfile = & yq -p=toml -o=json '.secrets' (Join-Path $testFnoxConfig 'config.toml') | ConvertFrom-Json
        Assert-Condition -Condition ($neoProfile.SOPS_AGE_KEY.provider -eq 'op' -and $neoProfile.SOPS_AGE_KEY.value -eq 'age.key/credential' -and
            -not $neoProfile.SOPS_AGE_KEY.PSObject.Properties['as_file']) -Message 'Machine root gets a direct SOPS_AGE_KEY reference from the plaintext backend header'
        $script:NeoStoreHash = (Get-FileHash -LiteralPath $neoStore).Hash

        $miserc = Get-Content -LiteralPath (Join-Path $testMiseConfig 'miserc.local.toml') -Raw
        Assert-Condition -Condition ($miserc -match '"backend-1password"') -Message 'miserc.local.toml selects backend-1password'

        # Verify mise loads conf.d/backends/mise.backend-1password.toml when selected in miserc.local.toml
        $backendEnvRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('env', '--json')
        Assert-Condition -Condition ($backendEnvRes.ExitCode -eq 0 -and $backendEnvRes.Output -match '"PERSONA_SECRET_BACKEND":\s*"1password"' -and
            $backendEnvRes.Output -notmatch '"FNOX_PROFILE":' -and $backendEnvRes.Output -match '"SOPS_AGE_KEY_CMD":\s*"fnox get SOPS_AGE_KEY"') -Message 'mise selects the backend and always-on SOPS key command without a fnox profile'

        # Verify OS keychain was bootstrapped: clear all key env vars and verify fnox age decrypts via keychain!
        Clear-PersonaEnvVars
        $fnoxProviders = (& fnox --no-daemon -c (Join-Path $testFnoxConfig 'config.toml') provider list 2>&1) -join "`n"
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $fnoxProviders -match 'op' -and $fnoxProviders -match 'age' -and $fnoxProviders -match 'keychain' -and $fnoxProviders -match 'openbao-test') -Message 'fnox loads 1password backend layer + persona providers cleanly'

        $kcTestCfg = Join-Path $testFnoxConfig 'fnox-kc-verify.toml'
        Copy-Item -LiteralPath (Join-Path $testFnoxConfig 'providers.local.toml') -Destination $kcTestCfg -Force
        $kcSetOut = "keychain-roundtrip-ok" | & fnox --no-daemon -c $kcTestCfg set ROUNDTRIP_TEST --provider age 2>&1
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message "fnox encrypted test secret using persona age recipients ($($kcSetOut -join '; '))"
        $roundtripVal = (& fnox --no-daemon -c $kcTestCfg get ROUNDTRIP_TEST | Out-String).Trim()
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $roundtripVal -eq 'keychain-roundtrip-ok') -Message "fnox decrypted age secret directly via bootstrapped OS keychain identity (val=$roundtripVal)"
        Remove-Item -LiteralPath $kcTestCfg -Force -ErrorAction SilentlyContinue

        # Re-run persona:apply using ONLY the bootstrapped OS keychain (no env vars, no key files)
        $env:PERSONA = 'neo'
        $env:PERSONA_OS_OVERRIDE = 'wsl'
        $wslRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($wslRes.ExitCode -eq 0) -Message 'persona:apply re-runs using OS keychain alone (no env vars or key files)'
        $miseWsl = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($miseWsl -match 'SSH_AUTH_SOCK\s*=.*\.ssh/agent\.sock' -and $miseWsl -match 'PERSONA_WSL_SSH_RELAY\s*=\s*"1"') -Message '1Password on WSL enables PERSONA_WSL_SSH_RELAY=1 and ~/.ssh/agent.sock'

        # Windows 1Password socket
        $env:PERSONA_OS_OVERRIDE = 'windows'
        $winRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($winRes.ExitCode -eq 0) -Message '1Password on Windows succeeded'
        $winAgentToml = Join-Path $testHome 'AppData/Local/1Password/config/ssh/agent.toml'
        Assert-Condition -Condition ((Test-Path -LiteralPath $winAgentToml) -and ((Get-Content -LiteralPath $winAgentToml -Raw) -match 'vault = "Development"')) -Message '1Password on Windows writes %LOCALAPPDATA%\1Password\config\ssh\agent.toml'
        $miseWin = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($miseWin -match 'openssh-ssh-agent' -and $miseWin -notmatch 'PERSONA_WSL_SSH_RELAY') -Message '1Password on Windows sets \\.\pipe\openssh-ssh-agent and disables WSL relay'

        # Linux (non-WSL) 1Password socket
        $env:PERSONA_OS_OVERRIDE = 'linux'
        $linRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($linRes.ExitCode -eq 0) -Message '1Password on Linux succeeded'
        $miseLin = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        if ($canSymlink) {
            # Dangling leftover link (repo copy already deleted) is replaced too.
            Remove-Item -LiteralPath $opAgentPath -Force
            New-Item -ItemType SymbolicLink -Path $opAgentPath -Target (Join-Path $testDotfiles '1password/missing-agent.toml') -Force | Out-Null
            $dangRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            Assert-Condition -Condition ($dangRes.ExitCode -eq 0 -and -not (Get-Item -LiteralPath $opAgentPath -Force).LinkType -and -not (Test-Path -LiteralPath (Join-Path $testDotfiles '1password/missing-agent.toml'))) -Message 'persona:apply replaces a dangling agent.toml symlink without recreating its target'
        }
        Assert-Condition -Condition ($miseLin -match '\.1password/agent\.sock' -and $miseLin -notmatch 'PERSONA_WSL_SSH_RELAY') -Message '1Password on Linux sets ~/.1password/agent.sock and disables WSL relay'

        # persona:status
        $statusRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:status')
        Assert-Condition -Condition ($statusRes.ExitCode -eq 0 -and $statusRes.Output -match 'PERSONA:\s+neo' -and $statusRes.Output -match 'PERSONA_BACKEND:\s+1password') -Message 'persona:status reports active persona and backend from the persona fragment'

        # Ensure no private keys exist inside ~/.config/mise
        $strayKeys = Get-ChildItem -LiteralPath $testMiseConfig -Recurse -File | Where-Object { $_.Name -match 'age\.(txt|key)$' }
        Assert-Condition -Condition ($null -eq $strayKeys -or $strayKeys.Count -eq 0) -Message 'No private age keys stored inside ~/.config/mise'
    }

    # -------------------------------------------------------------------------
    # Test 5: Bitwarden backend (macOS + WSL + Windows, FNOX_AGE_KEY_FILE input)
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '5. Bitwarden backend (rbw/bw) via FNOX_AGE_KEY_FILE' -Body {
        Clear-PersonaEnvVars
        $lockKeyFile = Join-Path $testRoot 'lock-age-key.txt'
        Set-Content -LiteralPath $lockKeyFile -Value $ephemeralLock.SecretKey -Encoding utf8NoBOM

        $env:PERSONA = 'commander-lock'
        $env:PERSONA_OS_OVERRIDE = 'macos'
        $env:FNOX_AGE_KEY_FILE = $lockKeyFile
        $env:PERSONA_SKIP_KEYCHAIN = '1'

        $res = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($res.ExitCode -eq 0) -Message "Bitwarden persona:apply (macOS) succeeded via FNOX_AGE_KEY_FILE ($($res.Output.Trim()))"

        $miseBw = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($miseBw -match '\.bitwarden-ssh-agent\.sock' -and $miseBw -match '\[bootstrap\.macos\.launchd\.agents\.persona-ssh-agent\]') -Message 'Bitwarden on macOS sets ~/.bitwarden-ssh-agent.sock and launchd agent'

        $fnoxBw = Get-Content -LiteralPath (Join-Path $testFnoxConfig 'providers.local.toml') -Raw
        Assert-Condition -Condition ($fnoxBw -match 'backend = "rbw"' -and $fnoxBw -match 'auth_command = "rbw unlock"' -and $fnoxBw -match 'folder = "ZionOps"') -Message 'fnox/providers.local.toml configures Bitwarden rbw backend, folder, and profile'
        $lockStore = Join-Path $testDotfiles 'personas/commander-lock.fnox.toml'
        $lockProfile = & yq -p=toml -o=json '.secrets' (Join-Path $testFnoxConfig 'config.toml') | ConvertFrom-Json
        Assert-Condition -Condition ($lockProfile.SOPS_AGE_KEY.provider -eq 'bitwarden' -and $lockProfile.SOPS_AGE_KEY.value -eq 'age-key/password') -Message 'Switching personas selects the matching Bitwarden SOPS key reference'
        Assert-Condition -Condition ((Get-FileHash -LiteralPath (Join-Path $testDotfiles 'personas/neo.fnox.toml')).Hash -eq $script:NeoStoreHash) -Message 'Switching personas preserves the inactive persona store'

        $bwProviders = (& fnox --no-daemon -c (Join-Path $testFnoxConfig 'config.toml') provider list 2>&1) -join "`n"
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $bwProviders -match 'bitwarden' -and $bwProviders -match 'age') -Message "fnox provider list resolves bitwarden backend layer cleanly (exit=$LASTEXITCODE, out=$bwProviders)"

        # Bitwarden on WSL enables relay
        $env:PERSONA_OS_OVERRIDE = 'wsl'
        $bwWslRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($bwWslRes.ExitCode -eq 0) -Message 'Bitwarden on WSL succeeded'
        $miseBwWsl = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($miseBwWsl -match '\.ssh/agent\.sock' -and $miseBwWsl -match 'PERSONA_WSL_SSH_RELAY\s*=\s*"1"') -Message 'Bitwarden on WSL enables PERSONA_WSL_SSH_RELAY=1 and ~/.ssh/agent.sock'
    }

    # -------------------------------------------------------------------------
    # Test 6: gopass backend (no SSH_AUTH_SOCK override, no WSL relay)
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '6. gopass backend (native ssh-agent, no WSL relay)' -Body {
        Clear-PersonaEnvVars
        $env:PERSONA = 'morpheus'
        $env:PERSONA_OS_OVERRIDE = 'wsl'
        $env:SOPS_AGE_KEY = $ephemeralMorpheus.SecretKey
        $env:PERSONA_SKIP_KEYCHAIN = '1'

        $res = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($res.ExitCode -eq 0) -Message "gopass persona:apply (WSL) succeeded ($($res.Output.Trim()))"

        $miseGp = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($miseGp -notmatch 'SSH_AUTH_SOCK' -and $miseGp -notmatch 'PERSONA_WSL_SSH_RELAY') -Message 'gopass backend does NOT override SSH_AUTH_SOCK or enable WSL relay'

        $sshGp = Get-Content -LiteralPath (Join-Path $testHome '.ssh/config.persona') -Raw
        Assert-Condition -Condition ($sshGp -match 'AddKeysToAgent yes' -and $sshGp -match 'IdentityFile .+/\.ssh/id_morpheus' -and $sshGp -notmatch 'IdentityAgent') -Message 'gopass ~/.ssh/config.persona uses AddKeysToAgent yes + local IdentityFile (no vault IdentityAgent)'

        $fnoxGp = Get-Content -LiteralPath (Join-Path $testFnoxConfig 'providers.local.toml') -Raw
        Assert-Condition -Condition ($fnoxGp -match 'mount = "ship-store"') -Message 'fnox/providers.local.toml configures gopass backend with mount'

        $gpProviders = (& fnox --no-daemon -c (Join-Path $testFnoxConfig 'config.toml') provider list 2>&1) -join "`n"
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $gpProviders -match 'gopass' -and $gpProviders -match 'age') -Message 'fnox provider list resolves gopass backend layer cleanly'
    }

    # -------------------------------------------------------------------------
    # Test 7: local backend (~/.config/fnox/age.txt default key discovery)
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '7. local backend (age-only, ~/.config/fnox/age.txt discovery, multi-key)' -Body {
        Clear-PersonaEnvVars
        $defaultAgeTxt = Join-Path $testFnoxConfig 'age.txt'
        Set-Content -LiteralPath $defaultAgeTxt -Value $ephemeralTrinity.SecretKey -Encoding utf8NoBOM

        $env:PERSONA = 'trinity'
        $env:PERSONA_OS_OVERRIDE = 'macos'
        $env:PERSONA_SKIP_KEYCHAIN = '1'

        $res = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
        Assert-Condition -Condition ($res.ExitCode -eq 0) -Message "local persona:apply succeeded via ~/.config/fnox/age.txt ($($res.Output.Trim()))"

        $miseLocal = Get-Content -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml') -Raw
        Assert-Condition -Condition ($miseLocal -notmatch 'SSH_AUTH_SOCK' -and $miseLocal -notmatch 'launchd' -and $miseLocal -notmatch 'PERSONA_WSL_SSH_RELAY') -Message 'local backend leaves SSH_AUTH_SOCK unset and creates no vault LaunchAgent'

        $sshLocal = Get-Content -LiteralPath (Join-Path $testHome '.ssh/config.persona') -Raw
        Assert-Condition -Condition ($sshLocal -match 'AddKeysToAgent yes' -and $sshLocal -match 'UseKeychain yes' -and $sshLocal -match 'Host bastion\.zion\.example\.com' -and $sshLocal -match 'IdentityFile .+/\.ssh/id_trinity_bastion' -and $sshLocal -match 'IdentitiesOnly yes' -and $sshLocal -match 'IdentityFile .+/\.ssh/id_trinity') -Message 'local ~/.ssh/config.persona routes per-host bastion key and default local key cleanly'

        $localProviders = (& fnox --no-daemon -c (Join-Path $testFnoxConfig 'config.toml') provider list 2>&1) -join "`n"
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $localProviders -match 'age' -and $localProviders -notmatch '(?m)^(op|bitwarden|gopass)$') -Message 'local fnox config exposes only age + keychain (no external vault provider)'
        $localKey = (& fnox --no-daemon get SOPS_AGE_KEY | Out-String).Trim()
        Assert-Condition -Condition ($LASTEXITCODE -eq 0 -and $localKey -eq $ephemeralTrinity.SecretKey) -Message 'Local SOPS key ciphertext decrypts with the independent local identity'
    }

    # -------------------------------------------------------------------------
    # Test 7a: key resolution, plaintext header, persona-keychain provider
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '7a. Key resolution via plaintext secret_backend/secret_key, recipient matching & keychain provider' -Body {
        Clear-PersonaEnvVars
        $oracleFixturePath = New-EncryptedTestPersona -Name 'the-oracle' -YamlContent @"
persona: the-oracle
secret_backend: gopass
secret_key: age/the-oracle
age:
  public_keys:
    - $($ephemeralOracle.PublicKey)
git:
  name: The Oracle
  email: oracle@matrix.example.com
  signing_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOracleTestSigningKey0000000000000000000001
ssh:
  keys:
    - name: primary
      public_key: ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOracleTestSigningKey0000000000000000000001
      signing: true
      authorized: true
fnox:
  default_provider: age
"@
        $oracleHdr = & yq -o=json '{"persona": .persona, "secret_backend": .secret_backend, "secret_key": .secret_key, "git_name": .git.name}' $oracleFixturePath | ConvertFrom-Json
        Assert-Condition -Condition ($oracleHdr.persona -eq 'the-oracle' -and $oracleHdr.secret_backend -eq 'gopass' -and $oracleHdr.secret_key -eq 'age/the-oracle' -and [string]$oracleHdr.git_name -like 'ENC*') -Message 'Test .sops.yaml leaves only the persona header in plaintext'

        # Fake gopass on PATH serves the oracle key for `age/the-oracle` only.
        $fakeBin = Join-Path $testRoot 'fakebin'
        New-Item -ItemType Directory -Path $fakeBin -Force | Out-Null
        $oracleKeyFile = Join-Path $testRoot 'oracle.key'
        Set-Content -LiteralPath $oracleKeyFile -Value $ephemeralOracle.SecretKey -Encoding utf8NoBOM
        $callLog = Join-Path $testRoot 'gopass-calls.log'
        if ($IsWindows) {
            Set-Content -LiteralPath (Join-Path $fakeBin 'gopass.cmd') -Encoding ascii -Value @"
@echo off
echo %*>>"$callLog"
if defined FAKE_GOPASS_FAIL (echo entry not found 1>&2 & exit /b 1)
echo %*| findstr /c:"age/the-oracle" >nul || (echo entry not found 1>&2 & exit /b 1)
type "$oracleKeyFile"
"@
        } else {
            $fakeGopass = Join-Path $fakeBin 'gopass'
            Set-Content -LiteralPath $fakeGopass -Encoding utf8NoBOM -Value @"
#!/bin/sh
echo "`$*" >> '$callLog'
[ -n "`$FAKE_GOPASS_FAIL" ] && { echo 'entry not found' >&2; exit 1; }
case "`$*" in *age/the-oracle*) cat '$oracleKeyFile' ;; *) echo 'entry not found' >&2; exit 1 ;; esac
"@
            & chmod +x $fakeGopass
        }
        $origPath = $env:PATH
        $env:PATH = "$fakeBin$([IO.Path]::PathSeparator)$origPath"
        try {
            # ~/.config/fnox/age.txt still holds trinity's key (test 7): a key that
            # is NOT a recipient here must be skipped, not abort resolution.
            Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testFnoxConfig 'age.txt')) -Message 'An unrelated key sits earlier in the chain (~/.config/fnox/age.txt)'

            $env:PERSONA = 'the-oracle'
            $env:PERSONA_OS_OVERRIDE = 'macos'
            $env:PERSONA_SKIP_KEYCHAIN = '1'
            $res = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            Assert-Condition -Condition ($res.ExitCode -eq 0 -and $res.Output -match 'Using age key from gopass:age/the-oracle') -Message "persona:apply fetches the key from the plaintext secret_backend/secret_key without prompting ($($res.Output.Trim()))"
            Assert-Condition -Condition ((Get-Content -LiteralPath $callLog -Raw) -match 'age/the-oracle') -Message 'gopass was asked for the secret_key reference'
            $gitOracle = Get-Content -LiteralPath (Join-Path $testHome '.gitconfig.machine') -Raw
            Assert-Condition -Condition ($gitOracle -match 'name = The Oracle') -Message '~/.gitconfig.machine generated for the-oracle'

            # Generated fnox config uses its own keychain provider name; Touch ID off.
            $fnoxOracle = Get-Content -LiteralPath (Join-Path $testFnoxConfig 'providers.local.toml') -Raw
            Assert-Condition -Condition ($fnoxOracle -match '(?m)^\[providers\.persona-keychain\]' -and $fnoxOracle -match 'provider = "persona-keychain"' -and $fnoxOracle -notmatch '(?m)^\[providers\.keychain\]') -Message 'providers.local.toml defines [providers.persona-keychain] and the age identity uses it'
            Assert-Condition -Condition ($fnoxOracle -notmatch 'touch_id') -Message 'PERSONA_KEYCHAIN_TOUCH_ID=0 leaves touch_id off'
            Assert-Condition -Condition ($res.Output -match 'touch_id=False') -Message 'persona:apply reports touch_id=False'

            # Touch ID forced on (macOS) is written to the provider; off on Linux.
            $env:PERSONA_KEYCHAIN_TOUCH_ID = '1'
            $tidRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            $fnoxTid = Get-Content -LiteralPath (Join-Path $testFnoxConfig 'providers.local.toml') -Raw
            Assert-Condition -Condition ($tidRes.ExitCode -eq 0 -and $tidRes.Output -match 'touch_id=True' -and $fnoxTid -match '(?ms)\[providers\.persona-keychain\][^\[]*touch_id = true') -Message 'PERSONA_KEYCHAIN_TOUCH_ID=1 on macOS sets touch_id = true on persona-keychain'
            $env:PERSONA_OS_OVERRIDE = 'linux'
            $linTid = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            $fnoxLinTid = Get-Content -LiteralPath (Join-Path $testFnoxConfig 'providers.local.toml') -Raw
            Assert-Condition -Condition ($linTid.ExitCode -eq 0 -and $fnoxLinTid -notmatch 'touch_id') -Message 'Touch ID is never enabled off macOS'
            $env:PERSONA_KEYCHAIN_TOUCH_ID = '0'
            $env:PERSONA_OS_OVERRIDE = 'macos'

            # Vault lookup fails and only an unrelated key exists: fail clearly, naming it.
            $env:FAKE_GOPASS_FAIL = '1'
            $failRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
            Assert-Condition -Condition ($failRes.ExitCode -ne 0 -and $failRes.Output -match 'No age private key matching a SOPS recipient' -and $failRes.Output -match [regex]::Escape($ephemeralTrinity.PublicKey)) -Message 'persona:apply fails clearly and lists the rejected (non-recipient) key'
            Assert-Condition -Condition ($failRes.Output -notmatch 'Where is the key stored') -Message 'PERSONA_NONINTERACTIVE=1 never prompts'
            Remove-Item Env:\FAKE_GOPASS_FAIL -ErrorAction SilentlyContinue

            # File name and plaintext persona must agree.
            $impostor = Join-Path $testDotfiles 'personas/agent-smith.yaml'
            Copy-Item -LiteralPath $oracleFixturePath -Destination $impostor -Force
            try {
                $env:PERSONA = 'agent-smith'
                $mmRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:apply')
                Assert-Condition -Condition ($mmRes.ExitCode -ne 0 -and $mmRes.Output -match "declares persona 'the-oracle', but PERSONA is 'agent-smith'") -Message 'persona:apply rejects a persona file whose plaintext persona does not match PERSONA'
            } finally {
                Remove-Item -LiteralPath $impostor -Force -ErrorAction SilentlyContinue
            }
        } finally {
            $env:PATH = $origPath
            Remove-Item Env:\FAKE_GOPASS_FAIL -ErrorAction SilentlyContinue
            $env:PERSONA_KEYCHAIN_TOUCH_ID = '0'
            Clear-PersonaEnvVars
        }
    }

    # -------------------------------------------------------------------------
    # Test 8: persona:reset preserves workspace env, ~/.gitconfig, ~/.ssh/config & keys
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '8. persona:reset restores blank slate' -Body {
        Clear-PersonaEnvVars
        # Simulate a Coder workspace that also had a backend selected
        Set-Content -LiteralPath (Join-Path $testMiseConfig 'miserc.local.toml') -Value 'env = ["coder", "backend-local"]' -Encoding utf8NoBOM
        $profileHashes = @{}
        foreach ($profileFile in Get-ChildItem -LiteralPath (Join-Path $testDotfiles 'personas') -Filter '*.fnox.toml' -File) {
            $profileHashes[$profileFile.FullName] = (Get-FileHash -LiteralPath $profileFile.FullName).Hash
        }

        $resetRes = Invoke-IsolatedMise -WorkDir $testWorkDir -Arguments @('run', 'persona:reset')
        Assert-Condition -Condition ($resetRes.ExitCode -eq 0) -Message "persona:reset succeeded ($($resetRes.Output.Trim()))"

        foreach ($removedRel in @('.gitconfig.machine', '.ssh/allowed_signers', '.ssh/authorized_keys', '.ssh/config.persona', '.config/1Password/ssh/agent.toml')) {
            Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $testHome $removedRel))) -Message "persona:reset removed ~/$removedRel"
        }
        Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $testMiseConfig 'conf.d/persona/mise.local.toml'))) -Message 'persona:reset removed the persona local fragment'

        $misercAfter = Get-Content -LiteralPath (Join-Path $testMiseConfig 'miserc.local.toml') -Raw
        Assert-Condition -Condition ($misercAfter -match '"coder"' -and $misercAfter -notmatch 'backend-') -Message 'persona:reset stripped backend-* while preserving coder env in miserc.local.toml'

        # Base files & private keys preserved
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testHome '.gitconfig')) -Message 'persona:reset preserved ~/.gitconfig'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testHome '.ssh/config')) -Message 'persona:reset preserved ~/.ssh/config'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testFnoxConfig 'age.txt')) -Message 'persona:reset preserved ~/.config/fnox/age.txt'
        foreach ($profilePath in $profileHashes.Keys) {
            Assert-Condition -Condition ((Get-FileHash -LiteralPath $profilePath).Hash -eq $profileHashes[$profilePath]) -Message "persona:reset preserved saved profile $([IO.Path]::GetFileName($profilePath))"
        }

        $resetApmManifest = Get-Item -LiteralPath (Join-Path $testHome '.apm/apm.yml') -Force
        Assert-Condition -Condition (-not $resetApmManifest.LinkType -and (Get-FileHash -LiteralPath $resetApmManifest.FullName).Hash -eq (Get-FileHash -LiteralPath (Join-Path $testDotfiles '.apm/apm.yml')).Hash) -Message 'persona:reset restores ~/.apm/apm.yml to the empty default manifest'
        Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $testHome '.config/apm/persona.apm.yml'))) -Message 'persona:reset removed the staged decrypted APM manifest'
        Assert-Condition -Condition (Test-Path -LiteralPath (Join-Path $testDotfiles 'personas/neo.apm.yaml') -PathType Leaf) -Message 'persona:reset preserved the encrypted personas/neo.apm.yaml'

        $fnoxAfterReset = & fnox --no-daemon -c (Join-Path $testFnoxConfig 'config.toml') config-files 2>&1
        Assert-Condition -Condition ($LASTEXITCODE -eq 0) -Message 'fnox config-files succeeds cleanly after persona:reset'
    }

    # -------------------------------------------------------------------------
    # Test 9: WSL relay gating (.wslrc and profile.linux.ps1)
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '9. WSL relay gating (.wslrc and profile.linux.ps1)' -Body {
        $wslrcText = Get-Content -LiteralPath (Join-Path $repoRoot '.wslrc') -Raw
        Assert-Condition -Condition ($wslrcText -match 'PERSONA_WSL_SSH_RELAY' -and $wslrcText -notmatch '\.1password/agent\.sock' -and $wslrcText -match '\.ssh/agent\.sock') -Message '.wslrc gates socat/npiperelay on PERSONA_WSL_SSH_RELAY=1 using ~/.ssh/agent.sock'

        $profLinux = Get-Content -LiteralPath (Join-Path $repoRoot 'profile.linux.ps1') -Raw
        Assert-Condition -Condition ($profLinux -match 'PERSONA_WSL_SSH_RELAY' -and $profLinux -notmatch '\.1password/agent\.sock' -and $profLinux -match '\.ssh/agent\.sock') -Message 'profile.linux.ps1 gates WSL relay on PERSONA_WSL_SSH_RELAY=1 using ~/.ssh/agent.sock'
    }

    # -------------------------------------------------------------------------
    # Test 10: Real user profile isolation check
    # -------------------------------------------------------------------------
    Invoke-TestSection -Name '10. Real user profile untouched' -Body {
        $realHomeAfter = Get-FileSnapshot -Paths $realHomeGuardPaths
        foreach ($p in $realHomeGuardPaths) {
            Assert-Condition -Condition ($realHomeBefore[$p] -eq $realHomeAfter[$p]) -Message "Real profile path untouched: $p"
        }
    }

    Write-Output "`nALL TESTS PASSED ($($script:Passed) assertions)."
    } finally {
        Pop-Location
    }
} finally {
    # Clean up test Windows Credential Manager entry
    if ($IsWindows) {
        & cmdkey "/delete:age-key.$testKeychainService" 2>$null | Out-Null
    }
    if ($IsMacOS) {
        foreach ($svc in @($testKeychainService, "$testKeychainService.touch-id")) {
            for ($i = 0; $i -lt 5; $i++) {
                & security delete-generic-password -s $svc 2>$null | Out-Null
                if ($LASTEXITCODE -ne 0) { break }
            }
        }
    }
    # Restore process environment variables cleanly (Remove-Item Env:\ when originally unset)
    foreach ($entry in $savedEnv.GetEnumerator()) {
        if ($null -eq $entry.Value) {
            Remove-Item -Path "Env:\$($entry.Key)" -ErrorAction SilentlyContinue
        } else {
            Set-Item -Path "Env:\$($entry.Key)" -Value $entry.Value
        }
    }
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
