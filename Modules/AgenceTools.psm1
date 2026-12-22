# AgenceTools.psm1 - Fonctions de l'outil de déploiement de l'agence

# Le poste est hors domaine : évite un avertissement au chargement du module ActiveDirectory
$env:ADPS_LoadDefaultDrive = 0

# ----------------------------------------------------------------------
# Fonctions communes
# ----------------------------------------------------------------------

function Write-AgenceLog {
    <#
    .SYNOPSIS
        Affiche un message et l'écrit dans le journal du jour (dossier Logs).
    .PARAMETER Message
        Texte à afficher.
    .PARAMETER Level
        Niveau du message : INFO, OK, ALERTE ou ERREUR.
    .EXAMPLE
        Write-AgenceLog -Message "Configuration valide" -Level OK
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [ValidateSet("INFO", "OK", "ALERTE", "ERREUR")]
        [string]$Level = "INFO"
    )

    # Une couleur par niveau
    $couleur = "Gray"
    if ($Level -eq "OK")     { $couleur = "Green" }
    if ($Level -eq "ALERTE") { $couleur = "Yellow" }
    if ($Level -eq "ERREUR") { $couleur = "Red" }

    $date = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $ligne = "$date [$Level] $Message"
    Write-Host $ligne -ForegroundColor $couleur

    # -WhatIf:$false : le journal est écrit même pendant une simulation
    try {
        $dossier = "$PSScriptRoot\..\Logs"
        $jour = Get-Date -Format "yyyyMMdd"
        New-Item -Path $dossier -ItemType Directory -Force -WhatIf:$false -ErrorAction Stop | Out-Null
        Add-Content -Path "$dossier\Agence_$jour.log" -Value $ligne -Encoding UTF8 -WhatIf:$false -ErrorAction Stop
    }
    catch {
        Write-Warning "Journal non écrit : $($_.Exception.Message)"
    }
}

function Import-AgenceCsv {
    <#
    .SYNOPSIS
        Lit un fichier CSV et vérifie qu'il contient les colonnes attendues.
    .PARAMETER Path
        Chemin du fichier CSV.
    .PARAMETER Columns
        Noms des colonnes obligatoires.
    .EXAMPLE
        Import-AgenceCsv -Path .\Data\serveurs.csv -Columns "Nom", "IP"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string[]]$Columns
    )

    if (-not (Test-Path -Path $Path)) {
        throw "fichier CSV introuvable : $Path"
    }

    $lignes = @(Import-Csv -Path $Path -Encoding UTF8 -ErrorAction Stop)
    if ($lignes.Count -eq 0) {
        throw "fichier CSV vide : $Path"
    }

    # Noms des colonnes présentes dans le fichier
    $presentes = $lignes[0].PSObject.Properties.Name
    foreach ($colonne in $Columns) {
        if ($presentes -notcontains $colonne) {
            throw "colonne $colonne absente de $Path"
        }
    }

    return $lignes
}

# ----------------------------------------------------------------------
# Mission 1 : vérifications
# ----------------------------------------------------------------------

function Get-AgenceConfig {
    <#
    .SYNOPSIS
        Lit config.json et vérifie son contenu.
    .DESCRIPTION
        Vérifie le JSON, les clés obligatoires et les fichiers CSV.
        Crée le dossier des rapports s'il n'existe pas.
    .PARAMETER Path
        Chemin du fichier config.json.
    .EXAMPLE
        $config = Get-AgenceConfig -Path .\config.json
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    # 1. Le fichier existe et contient du JSON valide
    if (-not (Test-Path -Path $Path)) {
        throw "Configuration invalide : fichier introuvable ($Path)"
    }
    try {
        $config = Get-Content -Path $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Configuration invalide : $Path n'est pas un JSON valide"
    }

    # 2. Les clés obligatoires sont remplies
    $cles = "DomainControllerIP", "DomainName", "DomainDN", "CredentialFile",
            "CsvEmployes", "CsvServeurs", "ReportDirectory", "DiskWarningThresholdGB"
    foreach ($cle in $cles) {
        if (-not $config.$cle) {
            throw "Configuration invalide : clé absente ou vide ($cle)"
        }
    }
    if ($config.DomainControllerIP -notmatch '^\d+\.\d+\.\d+\.\d+$') {
        throw "Configuration invalide : DomainControllerIP n'est pas une adresse IP"
    }
    if ($config.DiskWarningThresholdGB -notmatch '^\d+$') {
        throw "Configuration invalide : DiskWarningThresholdGB doit être un nombre entier"
    }

    # 3. Les fichiers CSV sont corrects, et le dossier des rapports existe
    try {
        Import-AgenceCsv -Path $config.CsvEmployes -Columns "Prenom", "Nom", "Departement", "Titre" | Out-Null
        Import-AgenceCsv -Path $config.CsvServeurs -Columns "Nom", "IP" | Out-Null

        if (-not (Test-Path -Path $config.ReportDirectory)) {
            New-Item -Path $config.ReportDirectory -ItemType Directory -ErrorAction Stop | Out-Null
            Write-AgenceLog -Message "Dossier des rapports créé : $($config.ReportDirectory)"
        }
    }
    catch {
        throw "Configuration invalide : $($_.Exception.Message)"
    }

    Write-AgenceLog -Message "Configuration valide" -Level OK
    return $config
}

function Get-AgenceCredential {
    <#
    .SYNOPSIS
        Récupère le compte administrateur du domaine.
    .DESCRIPTION
        Lit le fichier chiffré s'il existe. Sinon, demande le compte et propose de l'enregistrer.
    .PARAMETER Path
        Chemin du fichier XML chiffré.
    .EXAMPLE
        $credential = Get-AgenceCredential -Path C:\Temp\AdminCreds.xml
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidatePattern('\.xml$')]
        [string]$Path
    )

    try {
        if (Test-Path -Path $Path) {
            $credential = Import-Clixml -Path $Path -ErrorAction Stop
            Write-AgenceLog -Message "Identifiants importés depuis $Path" -Level OK
        }
        else {
            $credential = Get-Credential -Message "Compte administrateur du domaine (ex : LAB\Administrator)"
            if (-not $credential) {
                throw "saisie annulée"
            }

            $reponse = Read-Host "Enregistrer ces identifiants (chiffrés) dans $Path ? (O/N)"
            if ($reponse -eq "O") {
                $dossier = Split-Path -Path $Path -Parent
                New-Item -Path $dossier -ItemType Directory -Force -ErrorAction Stop | Out-Null
                $credential | Export-Clixml -Path $Path -ErrorAction Stop
                Write-AgenceLog -Message "Identifiants enregistrés dans $Path" -Level OK
            }
        }
    }
    catch {
        throw "Identifiants non disponibles : $($_.Exception.Message)"
    }

    return $credential
}

function Connect-AgenceDomain {
    <#
    .SYNOPSIS
        Teste l'accès à Active Directory et ouvre une CimSession vers le contrôleur de domaine.
    .PARAMETER Server
        Adresse IP du contrôleur de domaine.
    .PARAMETER DomainName
        Nom du domaine attendu.
    .PARAMETER Credential
        Compte administrateur du domaine.
    .EXAMPLE
        $session = Connect-AgenceDomain -Server 172.18.96.2 -DomainName lab.local -Credential $credential
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidatePattern('^\d+\.\d+\.\d+\.\d+$')]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential
    )

    # 1. Les outils RSAT sont installés
    try {
        Import-Module -Name ActiveDirectory, DnsServer -ErrorAction Stop
    }
    catch {
        throw "Outils RSAT absents : voir les prérequis dans README.md"
    }

    # 2. Active Directory répond
    try {
        $domaine = Get-ADDomain -Server $Server -Credential $Credential -ErrorAction Stop
        if ($domaine.DNSRoot -ne $DomainName) {
            throw "domaine trouvé : $($domaine.DNSRoot), attendu : $DomainName"
        }
        Write-AgenceLog -Message "Active Directory accessible : $DomainName" -Level OK
    }
    catch {
        throw "Active Directory inaccessible sur $Server : $($_.Exception.Message)"
    }

    # 3. La connexion à distance (WinRM) fonctionne
    try {
        $session = New-CimSession -ComputerName $Server -Credential $Credential -ErrorAction Stop
        Write-AgenceLog -Message "CimSession ouverte vers $Server" -Level OK
    }
    catch {
        throw "CimSession impossible vers $Server : $($_.Exception.Message)"
    }

    return $session
}

# ----------------------------------------------------------------------
# Mission 2 : comptes et DNS
# ----------------------------------------------------------------------

function New-AgencePassword {
    <#
    .SYNOPSIS
        Crée un mot de passe temporaire aléatoire et complexe.
    .PARAMETER Length
        Longueur du mot de passe.
    .EXAMPLE
        $motDePasse = New-AgencePassword -Length 16
    #>
    [CmdletBinding()]
    param(
        [ValidateRange(12, 30)]
        [int]$Length = 16
    )

    # Caractères tirés au hasard, puis un de chaque type pour respecter la complexité
    $caracteres = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789".ToCharArray()
    $texte = -join (Get-Random -InputObject $caracteres -Count ($Length - 4))
    $texte = $texte + "aA1!"

    return (ConvertTo-SecureString -String $texte -AsPlainText -Force)
}

function New-AgenceUsers {
    <#
    .SYNOPSIS
        Crée une OU par département et un compte par employé.
    .DESCRIPTION
        Ce qui existe déjà n'est pas recréé. Le mot de passe temporaire de chaque compte
        est enregistré, chiffré, dans le dossier des rapports.
    .PARAMETER CsvPath
        Fichier des employés (colonnes Prenom, Nom, Departement, Titre).
    .PARAMETER DomainName
        Nom du domaine, par exemple lab.local.
    .PARAMETER DomainDN
        Nom LDAP du domaine, par exemple DC=lab,DC=local.
    .PARAMETER Server
        Adresse IP du contrôleur de domaine.
    .PARAMETER Credential
        Compte administrateur du domaine.
    .PARAMETER ReportDirectory
        Dossier où enregistrer les mots de passe chiffrés.
    .EXAMPLE
        New-AgenceUsers -CsvPath .\Data\employes.csv -DomainName lab.local -DomainDN "DC=lab,DC=local" -Server 172.18.96.2 -Credential $credential -ReportDirectory .\Reports -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^DC=')]
        [string]$DomainDN,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^\d+\.\d+\.\d+\.\d+$')]
        [string]$Server,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ })]
        [string]$ReportDirectory
    )

    $employes = Import-AgenceCsv -Path $CsvPath -Columns "Prenom", "Nom", "Departement", "Titre"

    # 1. Une OU par département, sans les cases vides ni les doublons
    $departements = $employes.Departement | Where-Object { $_ -ne "" } | Sort-Object -Unique
    foreach ($departement in $departements) {
        try {
            $ou = Get-ADOrganizationalUnit -Filter "Name -eq '$departement'" -SearchBase $DomainDN -SearchScope OneLevel `
                -Server $Server -Credential $Credential -ErrorAction Stop

            if ($ou) {
                Write-AgenceLog -Message "OU $departement : existe déjà"
            }
            elseif ($PSCmdlet.ShouldProcess("OU $departement", "Créer")) {
                New-ADOrganizationalUnit -Name $departement -Path $DomainDN `
                    -Server $Server -Credential $Credential -ErrorAction Stop
                Write-AgenceLog -Message "OU $departement : créée" -Level OK
            }
        }
        catch {
            Write-AgenceLog -Message "OU $departement : $($_.Exception.Message)" -Level ERREUR
        }
    }

    # 2. Un compte par employé
    foreach ($employe in $employes) {
        if (-not $employe.Prenom -or -not $employe.Nom -or -not $employe.Departement) {
            Write-AgenceLog -Message "Employé ignoré, ligne incomplète : $($employe.Prenom) $($employe.Nom)" -Level ALERTE
            continue
        }

        # Identifiant pnom : première lettre du prénom + nom, en minuscules et sans espace
        $identifiant = $employe.Prenom.Substring(0, 1) + $employe.Nom
        $identifiant = $identifiant.Replace(" ", "").ToLower()

        try {
            $utilisateur = Get-ADUser -Filter "SamAccountName -eq '$identifiant'" `
                -Server $Server -Credential $Credential -ErrorAction Stop

            if ($utilisateur) {
                Write-AgenceLog -Message "Utilisateur $identifiant : existe déjà"
            }
            elseif ($PSCmdlet.ShouldProcess("Utilisateur $identifiant", "Créer")) {
                $motDePasse = New-AgencePassword

                New-ADUser -Name "$($employe.Prenom) $($employe.Nom)" `
                    -GivenName $employe.Prenom `
                    -Surname $employe.Nom `
                    -SamAccountName $identifiant `
                    -UserPrincipalName "$identifiant@$DomainName" `
                    -Department $employe.Departement `
                    -Title $employe.Titre `
                    -Path "OU=$($employe.Departement),$DomainDN" `
                    -AccountPassword $motDePasse `
                    -ChangePasswordAtLogon $true `
                    -Enabled $true `
                    -Server $Server -Credential $Credential -ErrorAction Stop
                Write-AgenceLog -Message "Utilisateur $identifiant : créé" -Level OK

                # Mot de passe enregistré chiffré, pour le transmettre à l'employé
                $compte = New-Object -TypeName PSCredential -ArgumentList $identifiant, $motDePasse
                $compte | Export-Clixml -Path "$ReportDirectory\MotDePasse_$identifiant.xml" -ErrorAction Stop
            }
        }
        catch {
            Write-AgenceLog -Message "Utilisateur $identifiant : $($_.Exception.Message)" -Level ERREUR
        }
    }
}

function Add-AgenceDnsRecords {
    <#
    .SYNOPSIS
        Crée les enregistrements DNS de type A des serveurs de l'agence.
    .DESCRIPTION
        Un nom qui existe déjà dans la zone n'est pas modifié.
    .PARAMETER CsvPath
        Fichier des serveurs (colonnes Nom, IP).
    .PARAMETER ZoneName
        Zone DNS, par exemple lab.local.
    .PARAMETER CimSession
        Session ouverte vers le serveur DNS.
    .EXAMPLE
        Add-AgenceDnsRecords -CsvPath .\Data\serveurs.csv -ZoneName lab.local -CimSession $session -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [string]$ZoneName,

        [Parameter(Mandatory = $true)]
        [CimSession]$CimSession
    )

    $serveurs = Import-AgenceCsv -Path $CsvPath -Columns "Nom", "IP"

    # Enregistrements A déjà présents dans la zone
    try {
        $existants = Get-DnsServerResourceRecord -ZoneName $ZoneName -RRType A -CimSession $CimSession -ErrorAction Stop
    }
    catch {
        throw "Zone DNS $ZoneName illisible : $($_.Exception.Message)"
    }

    foreach ($serveur in $serveurs) {
        try {
            $trouve = $existants | Where-Object { $_.HostName -eq $serveur.Nom }

            if ($trouve) {
                $ip = $trouve.RecordData.IPv4Address.IPAddressToString
                if ($ip -contains $serveur.IP) {
                    Write-AgenceLog -Message "DNS $($serveur.Nom) -> $($serveur.IP) : existe déjà"
                }
                else {
                    Write-AgenceLog -Message "DNS $($serveur.Nom) : existe avec une autre adresse ($ip), non modifié" -Level ALERTE
                }
            }
            elseif ($PSCmdlet.ShouldProcess("DNS $($serveur.Nom) -> $($serveur.IP)", "Créer")) {
                Add-DnsServerResourceRecordA -Name $serveur.Nom -IPv4Address $serveur.IP -ZoneName $ZoneName `
                    -CimSession $CimSession -ErrorAction Stop
                Write-AgenceLog -Message "DNS $($serveur.Nom) -> $($serveur.IP) : créé" -Level OK
            }
        }
        catch {
            Write-AgenceLog -Message "DNS $($serveur.Nom) : $($_.Exception.Message)" -Level ERREUR
        }
    }
}

# ----------------------------------------------------------------------
# Mission 3 : audit
# ----------------------------------------------------------------------

function Invoke-AgenceAudit {
    <#
    .SYNOPSIS
        Contrôle chaque serveur et enregistre un rapport CSV daté.
    .DESCRIPTION
        Teste le DNS, le ping et les ports 5985 et 3389. Si WinRM répond, lit aussi
        l'espace libre sur C: et l'état des services DNS et NTDS.
    .PARAMETER CsvPath
        Fichier des serveurs (colonnes Nom, IP).
    .PARAMETER DomainName
        Nom du domaine, par exemple lab.local.
    .PARAMETER DomainControllerIP
        Adresse IP du contrôleur de domaine, qui sert aussi de serveur DNS.
    .PARAMETER Credential
        Compte administrateur du domaine.
    .PARAMETER ReportDirectory
        Dossier des rapports.
    .PARAMETER DiskWarningThresholdGB
        Espace libre minimum sur C:, en Go. En dessous, le statut est ALERTE.
    .EXAMPLE
        Invoke-AgenceAudit -CsvPath .\Data\serveurs.csv -DomainName lab.local -DomainControllerIP 172.18.96.2 -Credential $credential -ReportDirectory .\Reports -DiskWarningThresholdGB 15
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ })]
        [string]$CsvPath,

        [Parameter(Mandatory = $true)]
        [string]$DomainName,

        [Parameter(Mandatory = $true)]
        [ValidatePattern('^\d+\.\d+\.\d+\.\d+$')]
        [string]$DomainControllerIP,

        [Parameter(Mandatory = $true)]
        [PSCredential]$Credential,

        [Parameter(Mandatory = $true)]
        [ValidateScript({ Test-Path -Path $_ })]
        [string]$ReportDirectory,

        [ValidateRange(1, 100000)]
        [int]$DiskWarningThresholdGB = 15
    )

    $serveurs = Import-AgenceCsv -Path $CsvPath -Columns "Nom", "IP"
    $dateFichier = Get-Date -Format "yyyyMMdd_HHmm"
    $resultats = @()

    foreach ($serveur in $serveurs) {
        Write-AgenceLog -Message "Audit de $($serveur.Nom) ($($serveur.IP))"

        # Valeurs de départ, remplacées si les tests réussissent
        $dns = "ECHEC"
        $ping = "ECHEC"
        $winrm = "FERME"
        $rdp = "FERME"
        $disqueLibre = ""
        $statutDisque = "NON TESTE"
        $serviceDns = "NON TESTE"
        $serviceNtds = "NON TESTE"
        $statut = "OK"
        $session = $null

        try {
            # 1. Résolution DNS, en interrogeant le contrôleur de domaine
            $reponse = Resolve-DnsName -Name "$($serveur.Nom).$DomainName" -Type A -Server $DomainControllerIP -DnsOnly -ErrorAction SilentlyContinue
            if ($reponse.IPAddress -contains $serveur.IP) { $dns = "OK" }

            # 2. Ping
            if (Test-Connection -ComputerName $serveur.IP -Count 2 -Quiet) { $ping = "OK" }

            # 3. Ports WinRM (5985) et RDP (3389)
            if (Test-NetConnection -ComputerName $serveur.IP -Port 5985 -InformationLevel Quiet -WarningAction SilentlyContinue) { $winrm = "OUVERT" }
            if (Test-NetConnection -ComputerName $serveur.IP -Port 3389 -InformationLevel Quiet -WarningAction SilentlyContinue) { $rdp = "OUVERT" }

            # 4. Disque et services, seulement si WinRM répond
            if ($winrm -eq "OUVERT") {
                $session = New-CimSession -ComputerName $serveur.IP -Credential $Credential -ErrorAction Stop

                $disque = Get-CimInstance -CimSession $session -ClassName Win32_LogicalDisk -Filter "DeviceID='C:'" -ErrorAction Stop
                $disqueLibre = [math]::Round($disque.FreeSpace / 1GB, 1)
                $statutDisque = "OK"
                if ($disqueLibre -lt $DiskWarningThresholdGB) { $statutDisque = "ALERTE" }

                $serviceDns = (Get-CimInstance -CimSession $session -ClassName Win32_Service -Filter "Name='DNS'" -ErrorAction Stop).State
                $serviceNtds = (Get-CimInstance -CimSession $session -ClassName Win32_Service -Filter "Name='NTDS'" -ErrorAction Stop).State
                if (-not $serviceDns)  { $serviceDns = "Absent" }
                if (-not $serviceNtds) { $serviceNtds = "Absent" }
            }

            # 5. Statut général du serveur
            if ($ping -eq "ECHEC" -and $winrm -eq "FERME") {
                $statut = "INJOIGNABLE"
            }
            elseif ($dns -eq "ECHEC" -or $winrm -eq "FERME" -or $statutDisque -eq "ALERTE" -or
                    $serviceDns -eq "Stopped" -or $serviceNtds -eq "Stopped") {
                $statut = "ALERTE"
            }
        }
        catch {
            $statut = "ERREUR"
            Write-AgenceLog -Message "$($serveur.Nom) : $($_.Exception.Message)" -Level ERREUR
        }
        finally {
            # La session est toujours fermée, même après une erreur
            if ($session) { Remove-CimSession -CimSession $session }
        }

        if ($statut -eq "OK") { Write-AgenceLog -Message "$($serveur.Nom) : $statut" -Level OK }
        else                  { Write-AgenceLog -Message "$($serveur.Nom) : $statut" -Level ALERTE }

        # On ajoute une ligne au rapport
        $resultats += [PSCustomObject]@{
            Date          = Get-Date -Format "yyyy-MM-dd HH:mm"
            Serveur       = $serveur.Nom
            IP            = $serveur.IP
            DNS           = $dns
            Ping          = $ping
            WinRM         = $winrm
            RDP           = $rdp
            DisqueLibreGo = $disqueLibre
            StatutDisque  = $statutDisque
            ServiceDNS    = $serviceDns
            ServiceNTDS   = $serviceNtds
            Statut        = $statut
        }
    }

    try {
        $rapport = "$ReportDirectory\Audit_Agence_$dateFichier.csv"
        $resultats | Export-Csv -Path $rapport -Delimiter ";" -Encoding UTF8 -NoTypeInformation -ErrorAction Stop
        Write-AgenceLog -Message "Rapport enregistré : $rapport" -Level OK
    }
    catch {
        throw "Rapport non enregistré : $($_.Exception.Message)"
    }

    return $resultats
}
