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

function Test-AgenceIPv4 {
    <#
    .SYNOPSIS
        Indique si un texte est une adresse IPv4 correcte (exemple : 172.18.96.2).
    .PARAMETER Address
        Texte à vérifier.
    .EXAMPLE
        Test-AgenceIPv4 -Address 172.18.96.2
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Address
    )

    $ip = $Address -as [ipaddress]
    return ($null -ne $ip -and $ip.AddressFamily -eq 'InterNetwork' -and $ip.ToString() -eq $Address)
}

function Import-AgenceCsv {
    <#
    .SYNOPSIS
        Lit un fichier CSV et vérifie que les colonnes attendues sont présentes.
    .DESCRIPTION
        S'arrête si une colonne manque. Une ligne incomplète est journalisée puis ignorée.
    .PARAMETER Path
        Chemin du fichier CSV.
    .PARAMETER Column
        Noms des colonnes obligatoires.
    .EXAMPLE
        Import-AgenceCsv -Path .\Data\serveurs.csv -Column Nom, IP
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Column
    )

    $fichier = Split-Path -Path $Path -Leaf
    try {
        $lignes = @(Import-Csv -Path $Path -Encoding UTF8 -ErrorAction Stop)
        if ($lignes.Count -eq 0) { throw 'le fichier est vide' }

        $manquantes = $Column | Where-Object { $_ -notin $lignes[0].PSObject.Properties.Name }
        if ($manquantes) { throw "colonne(s) absente(s) : $($manquantes -join ', ')" }
    }
    catch {
        throw "Lecture de $fichier impossible : $($_.Exception.Message)"
    }

    $numero = 1
    foreach ($ligne in $lignes) {
        $numero++
        $vides = $Column | Where-Object { [string]::IsNullOrWhiteSpace($ligne.$_) }
        if ($vides) {
            Write-AgenceLog -Message "$fichier, ligne $numero ignorée : $($vides -join ', ') vide" -Level ALERTE
        }
        else { $ligne }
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

        if (-not (Test-AgenceIPv4 -Address $config.DomainControllerIP)) {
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
        [ValidateScript({ Test-AgenceIPv4 -Address $_ })]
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

# ---------------------------------------------------------------------------
# Mission 2 : création des comptes et des enregistrements DNS
# ---------------------------------------------------------------------------

function New-AgencePassword {
    <#
    .SYNOPSIS
        Génère un mot de passe temporaire complexe et aléatoire.
    .PARAMETER Length
        Longueur du mot de passe (16 par défaut).
    .EXAMPLE
        $motDePasse = New-AgencePassword -Length 16
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param(
        [ValidateRange(12, 64)]
        [int]$Length = 16
    )

    Add-Type -AssemblyName System.Web -ErrorAction Stop
    # On recommence jusqu'à avoir une majuscule, une minuscule et un chiffre (3 symboles sont déjà imposés)
    do { $texte = [System.Web.Security.Membership]::GeneratePassword($Length, 3) }
    until ($texte -cmatch '[A-Z]' -and $texte -cmatch '[a-z]' -and $texte -match '[0-9]')

    $motDePasse = New-Object -TypeName System.Security.SecureString
    foreach ($caractere in $texte.ToCharArray()) { $motDePasse.AppendChar($caractere) }
    return $motDePasse
}

function New-AgenceUsers {
    <#
    .SYNOPSIS
        Crée les unités d'organisation et les comptes des employés de l'agence.
    .DESCRIPTION
        Une OU est créée par département. Les OU et les comptes déjà présents sont laissés tels quels.
        Les mots de passe temporaires sont enregistrés dans un fichier XML chiffré, lisible
        uniquement par l'utilisateur qui a lancé le script, sur le même poste.
    .PARAMETER CsvPath
        Fichier des employés (colonnes Prenom, Nom, Departement, Titre).
    .PARAMETER DomainName
        Nom DNS du domaine.
    .PARAMETER DomainDN
        Nom LDAP du domaine.
    .PARAMETER Server
        Adresse IP du contrôleur de domaine.
    .PARAMETER Credential
        Identifiants d'administration du domaine.
    .PARAMETER OutputDirectory
        Dossier où enregistrer les mots de passe temporaires chiffrés.
    .EXAMPLE
        New-AgenceUsers -CsvPath .\Data\employes.csv -DomainName lab.local -DomainDN 'DC=lab,DC=local' -Server 172.18.96.2 -Credential $cred -OutputDirectory .\Reports -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^DC=')]
        [string]$DomainDN,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-AgenceIPv4 -Address $_ })]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Container })]
        [string]$OutputDirectory
    )

    $ad = @{ Server = $Server; Credential = $Credential; ErrorAction = 'Stop' }
    $employes = @(Import-AgenceCsv -Path $CsvPath -Column 'Prenom', 'Nom', 'Departement', 'Titre')
    $nouveaux = @()

    try {
        # 1. Une OU par département
        foreach ($departement in ($employes.Departement | Sort-Object -Unique)) {
            try {
                $filtre = "Name -eq '$($departement -replace "'", "''")'"
                if (Get-ADOrganizationalUnit -Filter $filtre -SearchBase $DomainDN -SearchScope OneLevel @ad) {
                    Write-AgenceLog -Message "OU $departement : existe déjà"
                }
                elseif ($PSCmdlet.ShouldProcess("OU=$departement,$DomainDN", 'Créer une OU')) {
                    New-ADOrganizationalUnit -Name $departement -Path $DomainDN @ad
                    Write-AgenceLog -Message "OU $departement : créée" -Level OK
                }
            }
            catch {
                Write-AgenceLog -Message "OU $departement : $($_.Exception.Message)" -Level ERREUR
            }
        }

        # 2. Un compte par employé
        foreach ($employe in $employes) {
            # pnom : initiale du prénom + nom, sans accent ni espace, 20 caractères maximum
            $sam = ($employe.Prenom.Trim().Substring(0, 1) + $employe.Nom).Normalize('FormD') -replace '[^a-zA-Z0-9]', ''
            $sam = $sam.Substring(0, [Math]::Min(20, $sam.Length)).ToLower()

            try {
                if (Get-ADUser -Filter "SamAccountName -eq '$sam'" @ad) {
                    Write-AgenceLog -Message "Utilisateur $sam : existe déjà"
                }
                elseif ($PSCmdlet.ShouldProcess("$sam (OU $($employe.Departement))", 'Créer un utilisateur')) {
                    $motDePasse = New-AgencePassword
                    $compte = @{
                        Name                  = "$($employe.Prenom) $($employe.Nom)"
                        DisplayName           = "$($employe.Prenom) $($employe.Nom)"
                        GivenName             = $employe.Prenom
                        Surname               = $employe.Nom
                        SamAccountName        = $sam
                        UserPrincipalName     = "$sam@$DomainName"
                        Department            = $employe.Departement
                        Title                 = $employe.Titre
                        Path                  = "OU=$($employe.Departement),$DomainDN"
                        AccountPassword       = $motDePasse
                        ChangePasswordAtLogon = $true
                        Enabled               = $true
                    }
                    New-ADUser @compte @ad
                    $nouveaux += New-Object -TypeName PSCredential -ArgumentList "$sam@$DomainName", $motDePasse
                    Write-AgenceLog -Message "Utilisateur $sam : créé" -Level OK
                }
            }
            catch {
                Write-AgenceLog -Message "Utilisateur $sam : $($_.Exception.Message)" -Level ERREUR
            }
        }
    }
    finally {
        # Les mots de passe des comptes créés sont toujours sauvegardés, même après une erreur
        if ($nouveaux) {
            $fichier = Join-Path -Path $OutputDirectory -ChildPath "MotsDePasse_$(Get-Date -Format 'yyyyMMdd_HHmmss').xml"
            $nouveaux | Export-Clixml -Path $fichier -ErrorAction Stop
            Write-AgenceLog -Message "Mots de passe temporaires (chiffrés) : $fichier" -Level OK
        }
    }
}

function Add-AgenceDnsRecords {
    <#
    .SYNOPSIS
        Crée les enregistrements DNS de type A des serveurs de l'agence.
    .DESCRIPTION
        Un enregistrement déjà présent n'est pas recréé. S'il existe avec une autre adresse,
        une alerte est affichée et rien n'est modifié.
    .PARAMETER CsvPath
        Fichier des serveurs (colonnes Nom, IP).
    .PARAMETER ZoneName
        Zone DNS à compléter.
    .PARAMETER CimSession
        Session ouverte vers le serveur DNS.
    .EXAMPLE
        Add-AgenceDnsRecords -CsvPath .\Data\serveurs.csv -ZoneName lab.local -CimSession $session -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$ZoneName,

        [Parameter(Mandatory = $true)]
        [CimSession]$CimSession
    )

    $serveurs = @(Import-AgenceCsv -Path $CsvPath -Column 'Nom', 'IP')
    try {
        $existants = @(Get-DnsServerResourceRecord -ZoneName $ZoneName -RRType A -CimSession $CimSession -ErrorAction Stop)
    }
    catch {
        throw "Lecture de la zone DNS $ZoneName impossible : $($_.Exception.Message)"
    }

    foreach ($serveur in $serveurs) {
        try {
            if (-not (Test-AgenceIPv4 -Address $serveur.IP)) { throw "adresse IP invalide ($($serveur.IP))" }

            $adresses = @($existants | Where-Object { $_.HostName -eq $serveur.Nom } |
                          ForEach-Object { $_.RecordData.IPv4Address.IPAddressToString })

            if ($adresses -contains $serveur.IP) {
                Write-AgenceLog -Message "DNS $($serveur.Nom) -> $($serveur.IP) : existe déjà"
            }
            elseif ($adresses) {
                Write-AgenceLog -Message "DNS $($serveur.Nom) : existe avec une autre adresse ($($adresses -join ', ')), non modifié" -Level ALERTE
            }
            elseif ($PSCmdlet.ShouldProcess("$($serveur.Nom).$ZoneName -> $($serveur.IP)", 'Créer un enregistrement A')) {
                Add-DnsServerResourceRecordA -Name $serveur.Nom -IPv4Address $serveur.IP -ZoneName $ZoneName -CimSession $CimSession -ErrorAction Stop
                Write-AgenceLog -Message "DNS $($serveur.Nom) -> $($serveur.IP) : créé" -Level OK
            }
        }
        catch {
            Write-AgenceLog -Message "DNS $($serveur.Nom) : $($_.Exception.Message)" -Level ERREUR
        }
    }
}

# ---------------------------------------------------------------------------
# Mission 3 : audit réseau et système
# ---------------------------------------------------------------------------

function Test-AgenceNetwork {
    <#
    .SYNOPSIS
        Teste la résolution DNS, le ping et les ports WinRM (5985) et RDP (3389) d'un serveur.
    .PARAMETER Name
        Nom court du serveur.
    .PARAMETER IPAddress
        Adresse IP du serveur.
    .PARAMETER DomainName
        Nom DNS du domaine.
    .PARAMETER DnsServer
        Serveur DNS à interroger.
    .EXAMPLE
        Test-AgenceNetwork -Name dc01 -IPAddress 172.18.96.2 -DomainName lab.local -DnsServer 172.18.96.2
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-AgenceIPv4 -Address $_ })]
        [string]$IPAddress,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-AgenceIPv4 -Address $_ })]
        [string]$DnsServer
    )

    # Le nom doit exister et renvoyer l'adresse prévue
    $dns = 'ECHEC'
    try {
        $reponse = Resolve-DnsName -Name "$Name.$DomainName" -Type A -Server $DnsServer -DnsOnly -ErrorAction Stop
        if ($reponse.IPAddress -contains $IPAddress) { $dns = 'OK' }
    }
    catch {
        Write-AgenceLog -Message "$Name : résolution DNS impossible ($($_.Exception.Message))" -Level ALERTE
    }

    $port = @{ ComputerName = $IPAddress; InformationLevel = 'Quiet'; WarningAction = 'SilentlyContinue' }
    [PSCustomObject]@{
        DNS   = $dns
        Ping  = if (Test-Connection -ComputerName $IPAddress -Count 2 -Quiet) { 'OK' } else { 'ECHEC' }
        WinRM = if (Test-NetConnection @port -Port 5985) { 'OUVERT' } else { 'FERME' }
        RDP   = if (Test-NetConnection @port -Port 3389) { 'OUVERT' } else { 'FERME' }
    }
}

function Get-AgenceSystemState {
    <#
    .SYNOPSIS
        Lit à distance l'espace libre sur C: et l'état des services DNS et NTDS.
    .PARAMETER ComputerName
        Adresse IP du serveur à interroger.
    .PARAMETER Credential
        Identifiants d'administration.
    .EXAMPLE
        Get-AgenceSystemState -ComputerName 172.18.96.2 -Credential $cred
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-AgenceIPv4 -Address $_ })]
        [string]$ComputerName,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential
    )

    $session = $null
    try {
        $session = New-CimSession -ComputerName $ComputerName -Credential $Credential -ErrorAction Stop
        $disque = Get-CimInstance -CimSession $session -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
        $services = Get-CimInstance -CimSession $session -ClassName Win32_Service -Filter "Name='DNS' OR Name='NTDS'" -ErrorAction Stop

        $etat = @{ DNS = 'Absent'; NTDS = 'Absent' }
        foreach ($service in $services) { $etat[$service.Name] = $service.State }

        [PSCustomObject]@{
            DisqueLibreGo = [Math]::Round($disque.FreeSpace / 1GB, 1)
            ServiceDNS    = $etat['DNS']
            ServiceNTDS   = $etat['NTDS']
        }
    }
    catch {
        throw "Audit système impossible sur $ComputerName : $($_.Exception.Message)"
    }
    finally {
        if ($session) { Remove-CimSession -CimSession $session }
    }
}

function Invoke-AgenceAudit {
    <#
    .SYNOPSIS
        Contrôle les serveurs de l'agence et enregistre un rapport CSV horodaté.
    .DESCRIPTION
        Teste le réseau de chaque serveur, puis interroge à distance ceux dont le port WinRM est ouvert.
        Le rapport Audit_Agence_AAAAMMJJ_HHmm.csv est créé dans le dossier des rapports.
    .PARAMETER CsvPath
        Fichier des serveurs (colonnes Nom, IP).
    .PARAMETER DomainName
        Nom DNS du domaine.
    .PARAMETER DomainControllerIP
        Adresse du contrôleur de domaine, utilisé comme serveur DNS.
    .PARAMETER Credential
        Identifiants d'administration du domaine.
    .PARAMETER ReportDirectory
        Dossier des rapports.
    .PARAMETER DiskWarningThresholdGB
        Seuil d'alerte de l'espace libre sur C:, en Go.
    .EXAMPLE
        Invoke-AgenceAudit -CsvPath .\Data\serveurs.csv -DomainName lab.local -DomainControllerIP 172.18.96.2 -Credential $cred -ReportDirectory .\Reports -DiskWarningThresholdGB 15
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-AgenceIPv4 -Address $_ })]
        [string]$DomainControllerIP,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ -PathType Container })]
        [string]$ReportDirectory,

        [ValidateRange(1, 100000)]
        [int]$DiskWarningThresholdGB = 15
    )

    $date = Get-Date
    $serveurs = @(Import-AgenceCsv -Path $CsvPath -Column 'Nom', 'IP')

    $resultats = foreach ($serveur in $serveurs) {
        Write-AgenceLog -Message "Audit de $($serveur.Nom) ($($serveur.IP))"
        $ligne = [PSCustomObject]@{
            Date = $date.ToString('yyyy-MM-dd HH:mm'); Serveur = $serveur.Nom; IP = $serveur.IP
            DNS = 'ECHEC'; Ping = 'ECHEC'; WinRM = 'FERME'; RDP = 'FERME'
            DisqueLibreGo = $null; StatutDisque = 'NON TESTE'; ServiceDNS = 'NON TESTE'; ServiceNTDS = 'NON TESTE'
            Statut = 'OK'
        }

        try {
            # 1. Réseau
            $reseau = Test-AgenceNetwork -Name $serveur.Nom -IPAddress $serveur.IP -DomainName $DomainName -DnsServer $DomainControllerIP -ErrorAction Stop
            foreach ($test in 'DNS', 'Ping', 'WinRM', 'RDP') { $ligne.$test = $reseau.$test }

            # 2. Système, seulement si WinRM répond
            if ($ligne.WinRM -eq 'OUVERT') {
                $systeme = Get-AgenceSystemState -ComputerName $serveur.IP -Credential $Credential -ErrorAction Stop
                $ligne.DisqueLibreGo = $systeme.DisqueLibreGo
                $ligne.StatutDisque  = if ($systeme.DisqueLibreGo -lt $DiskWarningThresholdGB) { 'ALERTE' } else { 'OK' }
                $ligne.ServiceDNS    = $systeme.ServiceDNS
                $ligne.ServiceNTDS   = $systeme.ServiceNTDS
            }

            # 3. Statut général
            $serviceArrete = $ligne.ServiceDNS, $ligne.ServiceNTDS | Where-Object { $_ -notin 'Running', 'Absent', 'NON TESTE' }
            if ($ligne.Ping -eq 'ECHEC' -and $ligne.WinRM -eq 'FERME') { $ligne.Statut = 'INJOIGNABLE' }
            elseif ($ligne.DNS -eq 'ECHEC' -or $ligne.WinRM -eq 'FERME' -or $ligne.StatutDisque -eq 'ALERTE' -or $serviceArrete) { $ligne.Statut = 'ALERTE' }
        }
        catch {
            $ligne.Statut = 'ERREUR'
            Write-AgenceLog -Message "$($serveur.Nom) : $($_.Exception.Message)" -Level ERREUR
        }

        $niveau = if ($ligne.Statut -eq 'OK') { 'OK' } else { 'ALERTE' }
        Write-AgenceLog -Message "$($serveur.Nom) : $($ligne.Statut)" -Level $niveau
        $ligne
    }

    try {
        $rapport = Join-Path -Path $ReportDirectory -ChildPath "Audit_Agence_$($date.ToString('yyyyMMdd_HHmm')).csv"
        $resultats | Export-Csv -Path $rapport -Delimiter ';' -Encoding UTF8 -NoTypeInformation -ErrorAction Stop
        Write-AgenceLog -Message "Rapport enregistré : $rapport" -Level OK
    }
    catch {
        throw "Écriture du rapport impossible : $($_.Exception.Message)"
    }
    return $resultats
}
