#Requires -Version 5.1
#Requires -PSEdition Desktop
<#
.SYNOPSIS
    Déploie et contrôle l'infrastructure d'une nouvelle agence (Active Directory, DNS, audit).
.DESCRIPTION
    Script orchestrateur : il appelle les fonctions du module AgenceTools dans l'ordre.
    Si un prérequis n'est pas rempli, il s'arrête avec le code de sortie 1.
.PARAMETER ConfigPath
    Chemin du fichier de configuration (config.json à côté du script par défaut).
.EXAMPLE
    .\Main.ps1
.EXAMPLE
    .\Main.ps1 -WhatIf
    Simulation : affiche les créations prévues sans rien modifier.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateNotNullOrEmpty()]
    [string]$ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'config.json')
)

$session = $null
try {
    Import-Module -Name (Join-Path -Path $PSScriptRoot -ChildPath 'Modules\AgenceTools.psm1') -Force -ErrorAction Stop

    # Mission 1 : vérifications avant toute modification
    $config     = Get-AgenceConfig -Path $ConfigPath
    $credential = Get-AgenceCredential -Path $config.CredentialFile
    $session    = Connect-AgenceDomain -Server $config.DomainControllerIP -DomainName $config.DomainName -Credential $credential

    # Mission 2 : comptes Active Directory et enregistrements DNS
    $parametresUtilisateurs = @{
        CsvPath         = $config.CsvEmployes
        DomainName      = $config.DomainName
        DomainDN        = $config.DomainDN
        Server          = $config.DomainControllerIP
        Credential      = $credential
        OutputDirectory = $config.ReportDirectory
    }
    New-AgenceUsers @parametresUtilisateurs -WhatIf:$WhatIfPreference
    Add-AgenceDnsRecords -CsvPath $config.CsvServeurs -ZoneName $config.DomainName -CimSession $session -WhatIf:$WhatIfPreference

    # Mission 3 : audit et rapport (inutile pendant une simulation)
    if (-not $WhatIfPreference) {
        $parametresAudit = @{
            CsvPath                = $config.CsvServeurs
            DomainName             = $config.DomainName
            DomainControllerIP     = $config.DomainControllerIP
            Credential             = $credential
            ReportDirectory        = $config.ReportDirectory
            DiskWarningThresholdGB = $config.DiskWarningThresholdGB
        }
        Invoke-AgenceAudit @parametresAudit |
            Format-Table -Property Serveur, IP, DNS, Ping, WinRM, RDP, DisqueLibreGo, StatutDisque, ServiceDNS, ServiceNTDS, Statut -AutoSize
    }
}
catch {
    if (Get-Command -Name Write-AgenceLog -ErrorAction SilentlyContinue) {
        Write-AgenceLog -Message $_.Exception.Message -Level ERREUR
    }
    else { Write-Host "ERREUR : $($_.Exception.Message)" -ForegroundColor Red }   # module non chargé
    exit 1
}
finally {
    if ($session) { Remove-CimSession -CimSession $session -WhatIf:$false }
}
