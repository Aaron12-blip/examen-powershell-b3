# AgenceTools.psm1 - Fonctions métier de l'outil de déploiement de l'agence

# Dossier des journaux : Logs\ à la racine du projet
$script:LogDirectory = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Logs'

# Le poste est hors domaine : on évite que le module ActiveDirectory cherche un lecteur AD: par défaut
$env:ADPS_LoadDefaultDrive = 0

function Write-AgenceLog {
    <#
    .SYNOPSIS
        Affiche un message et l'écrit dans le journal du jour (dossier Logs).
    .PARAMETER Message
        Texte à journaliser.
    .PARAMETER Level
        Niveau du message : INFO, OK, ALERTE ou ERREUR.
    .EXAMPLE
        Write-AgenceLog -Message 'Configuration valide' -Level OK
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Message,

        [ValidateSet('INFO', 'OK', 'ALERTE', 'ERREUR')]
        [string]$Level = 'INFO'
    )

    $couleurs = @{ INFO = 'Gray'; OK = 'Green'; ALERTE = 'Yellow'; ERREUR = 'Red' }
    $ligne = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Host $ligne -ForegroundColor $couleurs[$Level]

    try {
        # -WhatIf:$false : on garde une trace écrite même pendant une simulation
        if (-not (Test-Path -Path $script:LogDirectory)) {
            New-Item -Path $script:LogDirectory -ItemType Directory -WhatIf:$false -ErrorAction Stop | Out-Null
        }
        $fichier = Join-Path -Path $script:LogDirectory -ChildPath "Agence_$(Get-Date -Format 'yyyyMMdd').log"
        Add-Content -Path $fichier -Value $ligne -Encoding UTF8 -WhatIf:$false -ErrorAction Stop
    }
    catch {
        Write-Warning "Journal non écrit : $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# Mission 1 : validation de l'environnement
# ---------------------------------------------------------------------------

function Get-AgenceConfig {
    <#
    .SYNOPSIS
        Charge config.json et vérifie son contenu.
    .DESCRIPTION
        Vérifie que le JSON est valide, que les clés obligatoires sont remplies et que les CSV
        existent et ne sont pas vides. Crée le dossier des rapports s'il n'existe pas.
        Les chemins relatifs sont calculés à partir du dossier de config.json.
    .PARAMETER Path
        Chemin du fichier config.json.
    .EXAMPLE
        $config = Get-AgenceConfig -Path .\config.json
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Path
    )

    try {
        if (-not (Test-Path -Path $Path -PathType Leaf)) { throw "fichier introuvable ($Path)" }

        $contenu = Get-Content -Path $Path -Raw -Encoding UTF8 -ErrorAction Stop
        try { $config = $contenu | ConvertFrom-Json -ErrorAction Stop }
        catch { throw "le contenu n'est pas un JSON valide ($($_.Exception.Message))" }

        # Clés obligatoires
        $cles = 'DomainControllerIP', 'DomainName', 'DomainDN', 'CredentialFile',
                'CsvEmployes', 'CsvServeurs', 'ReportDirectory', 'DiskWarningThresholdGB'
        $manquantes = $cles | Where-Object { [string]::IsNullOrWhiteSpace([string]$config.$_) }
        if ($manquantes) { throw "clé(s) absente(s) ou vide(s) : $($manquantes -join ', ')" }

        if (-not ($config.DomainControllerIP -as [ipaddress])) {
            throw "DomainControllerIP n'est pas une adresse IP valide ($($config.DomainControllerIP))"
        }
        if (($config.DiskWarningThresholdGB -as [int]) -lt 1) {
            throw 'DiskWarningThresholdGB doit être un nombre supérieur à 0'
        }

        # Chemins relatifs -> chemins complets
        $racine = Split-Path -Path (Resolve-Path -Path $Path).Path -Parent
        foreach ($cle in 'CsvEmployes', 'CsvServeurs', 'ReportDirectory') {
            if (-not [IO.Path]::IsPathRooted($config.$cle)) {
                $config.$cle = [IO.Path]::GetFullPath((Join-Path -Path $racine -ChildPath $config.$cle))
            }
        }

        # Fichiers CSV
        foreach ($csv in $config.CsvEmployes, $config.CsvServeurs) {
            if (-not (Test-Path -Path $csv -PathType Leaf)) { throw "fichier CSV introuvable ($csv)" }
            if (@(Import-Csv -Path $csv -ErrorAction Stop).Count -eq 0) { throw "fichier CSV vide ($csv)" }
        }

        # Dossier des rapports
        if (-not (Test-Path -Path $config.ReportDirectory -PathType Container)) {
            New-Item -Path $config.ReportDirectory -ItemType Directory -ErrorAction Stop | Out-Null
            Write-AgenceLog -Message "Dossier des rapports créé : $($config.ReportDirectory)"
        }

        Write-AgenceLog -Message 'Configuration valide' -Level OK
        return $config
    }
    catch {
        throw "Configuration invalide : $($_.Exception.Message)"
    }
}

function Get-AgenceCredential {
    <#
    .SYNOPSIS
        Récupère les identifiants d'administration du domaine.
    .DESCRIPTION
        Importe le fichier chiffré s'il existe. Sinon, demande les identifiants et propose de les
        enregistrer. Le fichier n'est lisible que par le même utilisateur sur le même poste.
    .PARAMETER Path
        Chemin du fichier XML créé par Export-Clixml.
    .EXAMPLE
        $cred = Get-AgenceCredential -Path C:\Temp\AdminCreds.xml
    #>
    [CmdletBinding()]
    [OutputType([PSCredential])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidatePattern('\.xml$')]
        [string]$Path
    )

    try {
        if (Test-Path -Path $Path -PathType Leaf) {
            $credential = Import-Clixml -Path $Path -ErrorAction Stop
            if ($credential -isnot [PSCredential]) { throw "$Path ne contient pas d'identifiants" }
            Write-AgenceLog -Message "Identifiants importés depuis $Path" -Level OK
            return $credential
        }

        $credential = Get-Credential -Message 'Compte administrateur du domaine (ex : LAB\Administrator)' -ErrorAction Stop
        if (-not $credential) { throw 'saisie annulée' }

        if ((Read-Host "Enregistrer ces identifiants (chiffrés) dans $Path ? (O/N)") -match '^o') {
            $dossier = Split-Path -Path $Path -Parent
            if (-not (Test-Path -Path $dossier)) {
                New-Item -Path $dossier -ItemType Directory -ErrorAction Stop | Out-Null
            }
            $credential | Export-Clixml -Path $Path -ErrorAction Stop
            Write-AgenceLog -Message "Identifiants enregistrés dans $Path" -Level OK
        }
        return $credential
    }
    catch {
        throw "Identifiants non disponibles : $($_.Exception.Message)"
    }
}

function Connect-AgenceDomain {
    <#
    .SYNOPSIS
        Teste l'accès à Active Directory et ouvre une CimSession vers le contrôleur de domaine.
    .PARAMETER Server
        Adresse IP du contrôleur de domaine.
    .PARAMETER DomainName
        Nom DNS du domaine attendu.
    .PARAMETER Credential
        Identifiants d'administration du domaine.
    .EXAMPLE
        $session = Connect-AgenceDomain -Server 172.18.96.2 -DomainName lab.local -Credential $cred
    #>
    [CmdletBinding()]
    [OutputType([CimSession])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ $_ -as [ipaddress] })]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential
    )

    foreach ($module in 'ActiveDirectory', 'DnsServer') {
        if (-not (Get-Module -Name $module -ListAvailable)) {
            throw "Module $module absent : installer les outils RSAT (voir README.md)"
        }
    }

    try {
        $domaine = Get-ADDomain -Server $Server -Credential $Credential -ErrorAction Stop
        if ($domaine.DNSRoot -ne $DomainName) { throw "domaine trouvé : $($domaine.DNSRoot), attendu : $DomainName" }
        Write-AgenceLog -Message "Active Directory accessible : $($domaine.DNSRoot)" -Level OK
    }
    catch {
        throw "Accès à Active Directory impossible sur $Server : $($_.Exception.Message)"
    }

    try {
        $session = New-CimSession -ComputerName $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog -Message "CimSession ouverte vers $Server" -Level OK
        return $session
    }
    catch {
        throw "Ouverture de la CimSession impossible vers $Server : $($_.Exception.Message)"
    }
}
