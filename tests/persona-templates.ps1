#!/usr/bin/env pwsh
# Renders personas/templates/*.tera through `mise dot apply` in a throwaway
# home, from fixture persona data, and checks the generated git and SSH files.
# Needs only mise on PATH; nothing is decrypted and no real config is touched.

$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "persona-templates-$([Guid]::NewGuid().ToString('N'))"
$testHome = Join-Path $testRoot 'home'
$workDir = Join-Path $testRoot 'work'
$dataFile = Join-Path $testHome '.local/state/dotfiles/persona.json'
$machineFile = Join-Path $testHome '.local/state/dotfiles/persona-machine.json'
$providersFile = Join-Path $testHome '.config/fnox/providers.local.toml'
$agentToml = if ($IsWindows) {
    Join-Path $testHome 'AppData/Local/1Password/config/ssh/agent.toml'
} else {
    Join-Path $testHome '.config/1Password/ssh/agent.toml'
}

$isolatedEnv = @{
    HOME                   = $testHome
    USERPROFILE            = $testHome
    MISE_CONFIG_DIR        = Join-Path $testHome '.config/mise'
    MISE_DATA_DIR          = Join-Path $testRoot 'data'
    MISE_STATE_DIR         = Join-Path $testRoot 'state'
    MISE_CACHE_DIR         = Join-Path $testRoot 'cache'
    MISE_GLOBAL_CONFIG_FILE = $null
    MISE_ENV               = $null
    MISE_YES               = '1'
    PERSONA                = $null
    PERSONA_OS_OVERRIDE    = $null
    PERSONA_DOTFILES_DIR   = Join-Path $testRoot 'dotfiles'
    WSL_DISTRO_NAME        = $null
}
$savedEnv = @{}
foreach ($name in $isolatedEnv.Keys) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

function Assert-That {
    param([bool]$Condition, [string]$Message, [string]$Detail)
    if (-not $Condition) { throw "FAILED: $Message`n$Detail" }
    Write-Output "ok - $Message"
}

function Invoke-Render {
    param([Parameter(Mandatory)][hashtable]$Persona, [string]$Platform, [hashtable]$Machine)
    New-Item -ItemType Directory -Path (Split-Path -Parent $dataFile) -Force | Out-Null
    $Persona | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $dataFile -Encoding utf8NoBOM
    if ($Machine) {
        $Machine | ConvertTo-Json | Set-Content -LiteralPath $machineFile -Encoding utf8NoBOM
    } else {
        Remove-Item -LiteralPath $machineFile -Force -ErrorAction SilentlyContinue
    }
    $env:PERSONA_OS_OVERRIDE = $Platform
    Push-Location -LiteralPath $workDir
    try {
        $output = (& mise dot apply --yes --force 2>&1) -join "`n"
        if ($LASTEXITCODE -ne 0) { throw "mise dot apply failed:`n$output" }
    } finally {
        Pop-Location
    }
}

function Read-Generated {
    param([Parameter(Mandatory)][string]$RelativePath)
    return (Get-Content -LiteralPath (Join-Path $testHome $RelativePath) -Raw) -replace "`r`n", "`n"
}

function New-Persona {
    param([Parameter(Mandatory)][string]$Backend, [hashtable]$Git, [object[]]$Keys, [hashtable]$BackendConfig, [string]$ExtraConfig)
    $persona = @{
        persona        = 'neo'
        secret_backend = $Backend
        git            = $Git
        ssh            = @{ keys = $Keys }
    }
    if ($BackendConfig) { $persona.backend = $BackendConfig }
    if ($ExtraConfig) { $persona.ssh.extra_config = $ExtraConfig }
    return $persona
}

try {
    New-Item -ItemType Directory -Path $isolatedEnv.MISE_CONFIG_DIR, $workDir -Force | Out-Null
    foreach ($name in $isolatedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $isolatedEnv[$name], 'Process') }

    # The real [dotfiles] entries, with ~/dotfiles pointed at this checkout.
    $entries = Get-Content -LiteralPath (Join-Path $repoRoot '.config/mise/config.toml'), (Join-Path $repoRoot '.config/mise/backends/mise.backend-1password.toml') |
        Where-Object { $_ -match 'personas/templates/' }
    Assert-That ($entries.Count -eq 7) 'config declares the identity files, the fnox providers, and both 1Password agent.toml targets' ($entries -join "`n")
    $root = $repoRoot.Replace('\', '/')
    # ...and the real variable that finds the Bitwarden SSH agent socket.
    $socketVar = [regex]::Match((Get-Content -LiteralPath (Join-Path $repoRoot '.config/mise/backends/mise.backend-bitwarden.toml') -Raw), "(?s)bitwarden_ssh_auth_sock = '{3}.*?'{3}")
    Assert-That $socketVar.Success 'the Bitwarden backend layer defines vars.bitwarden_ssh_auth_sock'
    $config = @('[settings]', 'experimental = true', '', '[vars]', $socketVar.Value, '', '[dotfiles]') + ($entries | ForEach-Object { $_.Replace('~/dotfiles/', "$root/") })
    Set-Content -LiteralPath (Join-Path $isolatedEnv.MISE_CONFIG_DIR 'config.toml') -Value $config -Encoding utf8NoBOM

    $keys = @(
        @{ name = 'blank'; public_key = '  ' },
        @{ name = 'primary'; public_key = 'ssh-ed25519 AAAAPrimary '; signing = $true },
        @{ name = 'gh'; public_key = 'ssh-ed25519 AAAAGitHub'; signing = $true; email = 'gh@example.com'; hosts = @('github.com', 'gist.github.com'); hostname = 'ssh.github.com'; user = 'git'; port = 443; identity_file = '~/.ssh/gh.pub' },
        @{ name = 'noauth'; public_key = 'ssh-ed25519 AAAANoAuth'; authorized = $false; hosts = @('box'); identity_file = '~/.ssh/box'; identities_only = $false },
        @{ name = 'global'; public_key = 'ssh-ed25519 AAAAGlobal'; identity_file = '~/.ssh/id_global' }
    )
    $git = @{ name = 'Thomas Anderson'; email = 'neo@matrix.example.com'; signing_key = ''; extra = [ordered]@{ github = @{ user = 'neo' }; commit = @{ gpgsign = $true } } }

    # 1Password on macOS: vault agent, per-host blocks, agent.toml vault list.
    Invoke-Render -Platform 'macos' -Persona (New-Persona -Backend '1password' -Git $git -Keys $keys `
            -BackendConfig @{ vault = 'Main'; ssh_agent_vaults = @('Private', 'Work') } -ExtraConfig "Host legacy`n  User old`n`n")

    $gitMachine = Read-Generated '.gitconfig.machine'
    Assert-That ($gitMachine.StartsWith("# Generated by mise persona:apply (neo) — do not edit by hand.`n# Update personas/neo.yaml with sops and re-run mise bootstrap.`n[user]`n`tname = Thomas Anderson`n`temail = neo@matrix.example.com`n`tsigningkey = ssh-ed25519 AAAAPrimary `n`n[")) '~/.gitconfig.machine has the identity and the first signing key' $gitMachine
    # Section order follows the persona data, so check each section on its own.
    Assert-That ($gitMachine.Contains("`n`n[github]`n`tuser = neo`n") -and $gitMachine.Contains("`n`n[commit]`n`tgpgsign = true`n")) '~/.gitconfig.machine has the extra sections, with booleans as true/false' $gitMachine

    $signers = Read-Generated '.ssh/allowed_signers'
    Assert-That ($signers -eq "neo@matrix.example.com ssh-ed25519 AAAAPrimary`ngh@example.com ssh-ed25519 AAAAGitHub`n") 'allowed_signers lists signing keys with their own or the git email' $signers

    $authorized = Read-Generated '.ssh/authorized_keys'
    Assert-That ($authorized -eq "ssh-ed25519 AAAAPrimary`nssh-ed25519 AAAAGitHub`nssh-ed25519 AAAAGlobal`n") 'authorized_keys skips blank keys and authorized: false' $authorized

    $sshConfig = Read-Generated '.ssh/config.persona'
    Assert-That ($sshConfig -eq @"
# Generated by mise persona:apply (neo / 1password / macos) — do not edit by hand.
Include ~/.ssh/1Password/config

Host github.com gist.github.com
  HostName ssh.github.com
  User git
  Port 443
  IdentityFile ~/.ssh/gh.pub
  IdentitiesOnly yes

Host box
  IdentityFile ~/.ssh/box

Host *
  IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

Host legacy
  User old

"@.Replace("`r`n", "`n")) 'config.persona (1password/macos) has host blocks, the vault agent, and extra_config' $sshConfig

    $agent = (Get-Content -LiteralPath $agentToml -Raw) -replace "`r`n", "`n"
    Assert-That ($agent -eq "# Generated by mise persona:apply (neo) — do not edit by hand.`n[[ssh-keys]]`nvault = `"Private`"`n[[ssh-keys]]`nvault = `"Work`"`n") '1Password agent.toml lists ssh_agent_vaults' $agent

    if (-not $IsWindows) {
        foreach ($name in '.ssh/authorized_keys', '.ssh/config.persona') {
            $mode = (& stat $(if ($IsMacOS) { '-f', '%Lp' } else { '-c', '%a' }) (Join-Path $testHome $name))
            Assert-That ($mode -eq '600') "$name is mode 600" $mode
        }
    }

    # Agent socket per backend and platform.
    $plainKeys = @(@{ public_key = 'ssh-ed25519 AAAAOnly' })
    $plainGit = @{ name = 'N'; email = 'n@example.com' }
    $agents = @(
        @{ Backend = '1password'; Platform = 'linux'; Expect = '  IdentityAgent "~/.1password/agent.sock"' },
        @{ Backend = '1password'; Platform = 'wsl'; Expect = '  IdentityAgent "~/.ssh/agent.sock"' },
        @{ Backend = '1password'; Platform = 'windows'; Expect = '  # Windows OpenSSH uses the native named pipe agent (\\.\pipe\openssh-ssh-agent).' },
        @{ Backend = 'bitwarden'; Platform = 'macos'; Expect = '  IdentityAgent "~/.bitwarden-ssh-agent.sock"' },
        @{ Backend = 'bitwarden'; Platform = 'linux'; Expect = '  IdentityAgent "~/.bitwarden-ssh-agent.sock"' },
        @{ Backend = 'bitwarden'; Platform = 'wsl'; Expect = '  IdentityAgent "~/.ssh/agent.sock"' },
        @{ Backend = 'bitwarden'; Platform = 'windows'; Expect = '  # Windows OpenSSH uses the native named pipe agent (\\.\pipe\openssh-ssh-agent).' }
    )
    foreach ($case in $agents) {
        Invoke-Render -Platform $case.Platform -Persona (New-Persona -Backend $case.Backend -Git $plainGit -Keys $plainKeys)
        $sshConfig = Read-Generated '.ssh/config.persona'
        $include = if ($case.Backend -eq '1password') { "Include ~/.ssh/1Password/config`n" } else { '' }
        Assert-That ($sshConfig -eq "# Generated by mise persona:apply (neo / $($case.Backend) / $($case.Platform)) — do not edit by hand.`n$include`nHost *`n$($case.Expect)`n") "config.persona agent for $($case.Backend) on $($case.Platform)" $sshConfig
    }
    Assert-That (-not (Test-Path -LiteralPath $agentToml)) 'agent.toml is removed for a non-1Password backend'

    # The vault comes from the persona: an op:// secret_key names it when backend.vault is absent.
    $opPersona = New-Persona -Backend '1password' -Git $plainGit -Keys $plainKeys
    $opPersona.secret_key = 'op://Nebuchadnezzar/age.key/credential'
    Invoke-Render -Platform 'macos' -Persona $opPersona
    Assert-That ((Get-Content -LiteralPath $agentToml -Raw) -match '(?m)^vault = "Nebuchadnezzar"$') 'agent.toml takes the vault from an op:// secret_key'
    Invoke-Render -Platform 'macos' -Persona (New-Persona -Backend '1password' -Git $plainGit -Keys $plainKeys -BackendConfig @{ vault = 'Zion "Main"' })
    Assert-That ((Get-Content -LiteralPath $agentToml -Raw).Contains('vault = "Zion \"Main\""')) 'agent.toml uses backend.vault, quoted for TOML'

    # Bitwarden with per-host keys: host blocks plus the Bitwarden agent, and no 1Password include.
    Invoke-Render -Platform 'macos' -Persona (New-Persona -Backend 'bitwarden' -Git $git -Keys $keys -BackendConfig @{ client = 'rbw' })
    $sshConfig = Read-Generated '.ssh/config.persona'
    Assert-That ($sshConfig -eq "# Generated by mise persona:apply (neo / bitwarden / macos) — do not edit by hand.`n`nHost github.com gist.github.com`n  HostName ssh.github.com`n  User git`n  Port 443`n  IdentityFile ~/.ssh/gh.pub`n  IdentitiesOnly yes`n`nHost box`n  IdentityFile ~/.ssh/box`n`nHost *`n  IdentityAgent `"~/.bitwarden-ssh-agent.sock`"`n") 'config.persona (bitwarden/macos) has host blocks and the Bitwarden agent' $sshConfig
    Assert-That (-not (Test-Path -LiteralPath $agentToml)) 'no 1Password agent.toml for a Bitwarden persona'
    Assert-That ((Read-Generated '.ssh/allowed_signers') -eq "neo@matrix.example.com ssh-ed25519 AAAAPrimary`ngh@example.com ssh-ed25519 AAAAGitHub`n") 'allowed_signers is the same for a Bitwarden persona'

    # gopass/local: native ssh-agent with global identity files; no signing flag falls back to the first key.
    Invoke-Render -Platform 'macos' -Persona (New-Persona -Backend 'gopass' -Git $plainGit -Keys @(
            @{ public_key = 'ssh-ed25519 AAAAFirst'; identity_file = '~/.ssh/id_first' },
            @{ public_key = 'ssh-ed25519 AAAAHost'; hosts = @('h'); identity_file = '~/.ssh/id_host' }))
    $sshConfig = Read-Generated '.ssh/config.persona'
    Assert-That ($sshConfig -eq "# Generated by mise persona:apply (neo / gopass / macos) — do not edit by hand.`n`nHost h`n  IdentityFile ~/.ssh/id_host`n  IdentitiesOnly yes`n`nHost *`n  AddKeysToAgent yes`n  IgnoreUnknown UseKeychain`n  UseKeychain yes`n  IdentityFile ~/.ssh/id_first`n") 'config.persona (gopass/macos) uses the native agent and global identity files' $sshConfig
    Assert-That ((Read-Generated '.gitconfig.machine') -match "(?m)^\tsigningkey = ssh-ed25519 AAAAFirst$") 'signing key falls back to the first key'
    Assert-That ((Read-Generated '.ssh/allowed_signers') -eq "n@example.com ssh-ed25519 AAAAFirst`n") 'allowed_signers falls back to the signing key'

    Invoke-Render -Platform 'linux' -Persona (New-Persona -Backend 'local' -Git (@{ name = 'N'; email = 'n@example.com'; signing_key = 'ssh-ed25519 AAAAExplicit' }) -Keys $plainKeys)
    $sshConfig = Read-Generated '.ssh/config.persona'
    Assert-That ($sshConfig -eq "# Generated by mise persona:apply (neo / local / linux) — do not edit by hand.`n`nHost *`n  AddKeysToAgent yes`n") 'config.persona (local/linux) has no keychain options' $sshConfig
    Assert-That ((Read-Generated '.gitconfig.machine') -match "(?m)^\tsigningkey = ssh-ed25519 AAAAExplicit$") 'an explicit git.signing_key wins'

    # fnox providers: complete tables, because fnox never merges a provider across files.
    function New-Machine {
        param([bool]$KeychainReady = $true, [bool]$TouchId, [bool]$AgeFile, [string]$SopsProvider = '', [string]$SopsReference = '')
        return @{
            keychain_service = 'fnox-global'; keychain_account = 'age-key'; touch_id = $TouchId; keychain_ready = $KeychainReady
            age_file_identity = $AgeFile; age_file_path = '/home/t/.config/fnox/age.txt'; sops_provider = $SopsProvider; sops_reference = $SopsReference
        }
    }
    Assert-That ((Get-Content -LiteralPath $providersFile -Raw) -match 'none until a persona has been applied' -and (Get-Content -LiteralPath $providersFile -Raw) -notmatch '\[providers') 'providers.local.toml is a stub without the machine facts'

    # The admin (neo) recipients come from the SOPS metadata of personas/neo.yaml.
    $personasDir = Join-Path $isolatedEnv.PERSONA_DOTFILES_DIR 'personas'
    New-Item -ItemType Directory -Path $personasDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $personasDir 'neo.yaml') -Encoding utf8NoBOM -Value "persona: neo`nsops:`n  age:`n    - recipient: age1pq1admin`n      enc: x`n    - recipient: age1adminclassic`n      enc: x`n"

    function New-FnoxPersona {
        param([string]$Name, [string]$Backend, [string[]]$AgeKeys, [hashtable]$BackendConfig, [hashtable]$Fnox, [hashtable]$KeySource)
        $persona = New-Persona -Backend $Backend -Git $plainGit -Keys $plainKeys -BackendConfig $BackendConfig
        $persona.persona = $Name
        $persona.age = @{ public_keys = $AgeKeys }
        if ($KeySource) { $persona.age.key_source = $KeySource }
        if ($Fnox) { $persona.fnox = $Fnox }
        return $persona
    }

    # Bitwarden (rbw), classic keys only: persona keys then admin keys, all kept.
    Invoke-Render -Platform 'macos' -Machine (New-Machine -TouchId $true -SopsProvider 'bitwarden' -SopsReference 'age.key/notes') -Persona (
        New-FnoxPersona -Name 'trinity' -Backend 'bitwarden' -AgeKeys @('age1trinity', 'age1trinity', 'age1trinityold') `
            -BackendConfig @{ client = 'rbw'; folder = 'Keys'; organization_id = 'org-1' } `
            -Fnox @{ default_provider = 'bitwarden'; providers = @{ 'open.bao' = [ordered]@{ type = 'vault'; address = 'https://bao.example.com'; tls = $true; port = 8200 } } })
    Set-Content -LiteralPath (Join-Path $personasDir 'neo.yaml') -Encoding utf8NoBOM -Value "persona: neo`nsops:`n  age:`n    - recipient: age1adminclassic`n      enc: x`n    - recipient: age1trinityold`n      enc: x`n"
    Invoke-Render -Platform 'macos' -Machine (New-Machine -TouchId $true -SopsProvider 'bitwarden' -SopsReference 'age.key/notes') -Persona (
        New-FnoxPersona -Name 'trinity' -Backend 'bitwarden' -AgeKeys @('age1trinity', 'age1trinity', 'age1trinityold') `
            -BackendConfig @{ client = 'rbw'; folder = 'Keys'; organization_id = 'org-1' } `
            -Fnox @{ default_provider = 'bitwarden'; providers = @{ 'open.bao' = [ordered]@{ type = 'vault'; address = 'https://bao.example.com'; tls = $true; port = 8200 } } })
    $providers = (Get-Content -LiteralPath $providersFile -Raw) -replace "`r`n", "`n"
    Assert-That ($providers.StartsWith(@"
#:schema https://fnox.jdx.dev/schema.json

# Generated by mise persona:apply (trinity / bitwarden) — do not edit by hand.
default_provider = "bitwarden"

# Separate from the shared keychain provider in config.global.toml.
[providers.persona-keychain]
type = "keychain"
service = "fnox-global"
touch_id = true

[providers.bitwarden]
type = "bitwarden"
backend = "rbw"
auth_command = "rbw unlock"
folder = "Keys"
organization_id = "org-1"

[providers.age]
type = "age"
default_identity = "bitwarden"

[providers.age.recipients]
trinity = "age1trinity"
trinity-1 = "age1trinityold"
neo = "age1adminclassic"

[providers.age.identities]
keychain = { provider = "persona-keychain", value = "age-key" }
bitwarden = { provider = "bitwarden", value = "age.key/notes" }

[providers."open.bao"]

"@.Replace("`r`n", "`n"))) 'fnox providers for a Bitwarden (rbw) persona' $providers
    Assert-That ($providers.EndsWith("`n`n# Where this persona's age key lives.`n[secrets]`nSOPS_AGE_KEY = { provider = `"bitwarden`", value = `"age.key/notes`" }`n")) 'the providers file ends with where the age key lives' $providers
    # Field order follows the persona data, so check the custom provider's fields one by one.
    $custom = $providers.Substring($providers.IndexOf('[providers."open.bao"]'))
    Assert-That (@('type = "vault"', 'address = "https://bao.example.com"', 'tls = true', 'port = 8200' | Where-Object { $custom.Contains("`n$_`n") }).Count -eq 4) 'a custom fnox provider keeps its string, boolean, and number fields' $custom

    # 1Password with a post-quantum key: classic recipients are left out; vault and account carried over.
    Set-Content -LiteralPath (Join-Path $personasDir 'neo.yaml') -Encoding utf8NoBOM -Value "persona: neo`nsops:`n  age:`n    - recipient: age1pq1admin`n      enc: x`n    - recipient: age1adminclassic`n      enc: x`n"
    Invoke-Render -Platform 'macos' -Machine (New-Machine -KeychainReady $false -SopsProvider 'op' -SopsReference 'age.key/credential') -Persona (
        New-FnoxPersona -Name 'trinity' -Backend '1password' -AgeKeys @('age1trinityclassic', 'age1pq1trinity') -BackendConfig @{ vault = 'Zion'; account = 'my.1password.com' })
    $providers = (Get-Content -LiteralPath $providersFile -Raw) -replace "`r`n", "`n"
    Assert-That ($providers.Contains("default_provider = `"age`"`n") -and $providers -notmatch 'touch_id') 'default_provider is age and Touch ID is off unless set' $providers
    Assert-That ($providers.Contains("`n[providers.op]`ntype = `"1password`"`nvault = `"Zion`"`naccount = `"my.1password.com`"`n")) '1Password provider carries the persona vault and account' $providers
    Assert-That ($providers.Contains("`n[providers.age.recipients]`ntrinity-1 = `"age1pq1trinity`"`nneo = `"age1pq1admin`"`n`n")) 'only post-quantum recipients are kept once one exists, with their original labels' $providers
    Assert-That ($providers.Contains("default_identity = `"op`"`n") -and $providers.Contains("`nop = { provider = `"op`", value = `"age.key/credential`" }`n")) 'the vault identity is the default without the keychain' $providers

    Invoke-Render -Platform 'macos' -Machine (New-Machine -SopsProvider 'op' -SopsReference 'age.key/credential') -Persona (New-FnoxPersona -Name 'trinity' -Backend '1password' -AgeKeys @('age1trinity'))
    Assert-That ((Get-Content -LiteralPath $providersFile -Raw) -notmatch '(?m)^vault = ') '1Password provider has no default vault'
    $opPersona = New-FnoxPersona -Name 'trinity' -Backend '1password' -AgeKeys @('age1trinity')
    $opPersona.secret_key = 'op://Nebuchadnezzar/age.key/credential'
    Invoke-Render -Platform 'macos' -Machine (New-Machine -SopsProvider 'op' -SopsReference 'op://Nebuchadnezzar/age.key/credential') -Persona $opPersona
    Assert-That ((Get-Content -LiteralPath $providersFile -Raw) -match '(?m)^vault = "Nebuchadnezzar"$') '1Password provider takes the vault from an op:// secret_key'
    Assert-That ((Get-Content -LiteralPath $providersFile -Raw) -match '(?m)^default_identity = "op"$') 'the vault identity is the default even when the keychain is ready'

    # neo itself: no admin recipients added. gopass mount. A usable age.txt is listed, but the vault stays the default.
    Invoke-Render -Platform 'linux' -Machine (New-Machine -KeychainReady $false -AgeFile $true -SopsProvider 'gopass' -SopsReference 'age/neo') -Persona (
        New-FnoxPersona -Name 'neo' -Backend 'gopass' -AgeKeys @('age1neo') -BackendConfig @{ mount = 'team' })
    $providers = (Get-Content -LiteralPath $providersFile -Raw) -replace "`r`n", "`n"
    Assert-That ($providers.Contains("`n[providers.gopass]`ntype = `"gopass`"`nmount = `"team`"`n") -and $providers.Contains("`n[providers.age.recipients]`nneo = `"age1neo`"`n`n")) 'gopass provider with a mount; neo lists only its own keys' $providers
    Assert-That ($providers.Contains("default_identity = `"gopass`"`n") -and $providers.Contains("`nfile = `"/home/t/.config/fnox/age.txt`"`ngopass = { provider = `"gopass`", value = `"age/neo`" }`n")) 'the vault identity is the default over a usable age.txt' $providers

    # local: no vault provider; a legacy key_source still becomes an identity.
    Invoke-Render -Platform 'linux' -Machine (New-Machine) -Persona (
        New-FnoxPersona -Name 'trinity' -Backend 'local' -AgeKeys @('age1trinity') -KeySource @{ provider = 'op'; value = 'legacy/key' })
    $providers = (Get-Content -LiteralPath $providersFile -Raw) -replace "`r`n", "`n"
    Assert-That ($providers -notmatch '\[providers\.(op|bitwarden|gopass)\]' -and $providers.Contains("`nkeychain = { provider = `"persona-keychain`", value = `"age-key`" }`nop = { provider = `"op`", value = `"legacy/key`" }`n")) 'local persona has no vault provider but keeps a legacy key_source identity' $providers
    Assert-That ($providers.Contains("default_identity = `"keychain`"`n")) 'a local persona defaults to the keychain identity' $providers
    Invoke-Render -Platform 'linux' -Machine (New-Machine -KeychainReady $false -AgeFile $true) -Persona (New-FnoxPersona -Name 'trinity' -Backend 'local' -AgeKeys @('age1trinity'))
    Assert-That ((Get-Content -LiteralPath $providersFile -Raw) -match '(?m)^default_identity = "file"$') 'a local persona falls back to age.txt when the keychain is not ready'

    # First stage: before anything is decrypted, the plaintext header of the selected
    # persona's file is enough for fnox to fetch the age key.
    $header = { param($Name, $Backend, $Key) Set-Content -LiteralPath (Join-Path $personasDir "$Name.yaml") -Encoding utf8NoBOM -Value "persona: $Name`nsecret_backend: $Backend`nsecret_key: $Key`ngit:`n  name: ENC[AES256_GCM,data:x,type:str]`n" }
    & $header 'oracle' 'bitwarden' 'Age Key PQ/password'
    & $header 'smith' '1password' 'op://Matrix/age.key/credential'
    & $header 'niobe' '1password' 'age.key/credential'
    & $header 'link' 'gopass' 'age/link'
    & $header 'tank' 'local' 'age-key'
    Remove-Item -LiteralPath $dataFile, $machineFile -Force -ErrorAction SilentlyContinue
    $renderFirstStage = {
        param([string]$Name)
        $env:PERSONA = $Name
        Push-Location -LiteralPath $workDir
        try { $output = (& mise dot apply --yes --force 2>&1) -join "`n"; if ($LASTEXITCODE -ne 0) { throw "mise dot apply failed:`n$output" } } finally { Pop-Location; $env:PERSONA = $null }
        return (Get-Content -LiteralPath $providersFile -Raw) -replace "`r`n", "`n"
    }
    $providers = & $renderFirstStage 'oracle'
    Assert-That ($providers.EndsWith("`n[providers.bitwarden]`ntype = `"bitwarden`"`nbackend = `"bw`"`n`n[secrets]`nSOPS_AGE_KEY = { provider = `"bitwarden`", value = `"Age Key PQ/password`" }`n") -and $providers -notmatch 'providers\.age') 'first stage for Bitwarden: the provider and the key reference only' $providers
    $env:PERSONA_BW_CLIENT = 'rbw'
    Assert-That ((& $renderFirstStage 'oracle').Contains("backend = `"rbw`"`nauth_command = `"rbw unlock`"`n")) 'first stage honours PERSONA_BW_CLIENT'
    $env:PERSONA_BW_CLIENT = $null
    $providers = & $renderFirstStage 'smith'
    Assert-That ($providers.Contains("`n[providers.op]`ntype = `"1password`"`nvault = `"Matrix`"`n`n[secrets]`nSOPS_AGE_KEY = { provider = `"op`", value = `"op://Matrix/age.key/credential`" }`n")) 'first stage for 1Password takes the vault from an op:// secret_key' $providers
    Assert-That ((& $renderFirstStage 'niobe') -notmatch '(?m)^vault = ') 'first stage has no default 1Password vault'
    $env:PERSONA_OP_VAULT = 'Zion'
    Assert-That ((& $renderFirstStage 'niobe') -match '(?m)^vault = "Zion"$') 'first stage honours PERSONA_OP_VAULT'
    $env:PERSONA_OP_VAULT = $null
    $env:PERSONA_GOPASS_MOUNT = 'team'
    $providers = & $renderFirstStage 'link'
    Assert-That ($providers.Contains("`n[providers.gopass]`ntype = `"gopass`"`nmount = `"team`"`n`n[secrets]`nSOPS_AGE_KEY = { provider = `"gopass`", value = `"age/link`" }`n")) 'first stage for gopass' $providers
    $env:PERSONA_GOPASS_MOUNT = $null
    foreach ($name in @('tank', 'nobody')) {
        Assert-That ((& $renderFirstStage $name) -notmatch '\[providers|\[secrets') "no first stage for '$name' (local backend or no persona file)"
    }
    # A persona applied earlier does not answer for a different one selected now.
    Invoke-Render -Platform 'linux' -Machine (New-Machine -SopsProvider 'gopass' -SopsReference 'age/neo') -Persona (New-FnoxPersona -Name 'neo' -Backend 'gopass' -AgeKeys @('age1neo'))
    $providers = & $renderFirstStage 'oracle'
    Assert-That ($providers.Contains('[providers.bitwarden]') -and $providers -notmatch 'age1neo|gopass') 'switching persona renders the first stage for the new one, not the old providers' $providers
    Assert-That ((& $renderFirstStage 'neo').Contains('neo = "age1neo"')) 'the applied persona keeps its full providers'

    # Bitwarden's socket depends on how the desktop app was installed.
    if (-not $IsWindows) {
        $bwPersona = { param($Config) New-Persona -Backend 'bitwarden' -Git $plainGit -Keys $plainKeys -BackendConfig $Config }
        $sandboxDir = if ($IsMacOS) { 'Library/Containers/com.bitwarden.desktop/Data' } else { '.var/app/com.bitwarden.desktop/data' }
        $nativePlatform = if ($IsMacOS) { 'macos' } else { 'linux' }
        New-Item -ItemType Directory -Path (Join-Path $testHome $sandboxDir) -Force | Out-Null
        Invoke-Render -Platform $nativePlatform -Persona (& $bwPersona @{ client = 'bw' })
        Assert-That ((Read-Generated '.ssh/config.persona').Contains("  IdentityAgent `"~/$sandboxDir/.bitwarden-ssh-agent.sock`"`n")) 'a sandboxed Bitwarden install (App Store or Flatpak) uses the socket in its data directory' (Read-Generated '.ssh/config.persona')
        Assert-That ((& mise vars bitwarden_ssh_auth_sock) -eq "$($testHome.Replace('\', '/'))/$sandboxDir/.bitwarden-ssh-agent.sock") 'mise vars reports the same absolute socket path'
        Invoke-Render -Platform $nativePlatform -Persona (& $bwPersona @{ ssh_auth_sock = '~/run/bw agent.sock' })
        Assert-That ((Read-Generated '.ssh/config.persona').Contains("  IdentityAgent `"~/run/bw agent.sock`"`n")) 'backend.ssh_auth_sock pins the Bitwarden socket' (Read-Generated '.ssh/config.persona')
        Remove-Item -LiteralPath (Join-Path $testHome ($sandboxDir -split '/')[0]) -Recurse -Force
    }

    # No applied persona: every generated file is removed.
    Remove-Item -LiteralPath $dataFile, $machineFile -Force -ErrorAction SilentlyContinue
    Push-Location -LiteralPath $workDir
    try {
        $output = (& mise dot apply --yes --force 2>&1) -join "`n"
        if ($LASTEXITCODE -ne 0) { throw "mise dot apply failed:`n$output" }
    } finally { Pop-Location }
    foreach ($name in '.gitconfig.machine', '.ssh/allowed_signers', '.ssh/authorized_keys', '.ssh/config.persona') {
        Assert-That (-not (Test-Path -LiteralPath (Join-Path $testHome $name))) "$name is removed when no persona has been applied"
    }
    Assert-That ((Get-Content -LiteralPath $providersFile -Raw) -notmatch '\[providers') 'providers.local.toml goes back to a stub when no persona has been applied'

    Write-Output 'Persona template tests passed.'
} finally {
    foreach ($name in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name], 'Process') }
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
