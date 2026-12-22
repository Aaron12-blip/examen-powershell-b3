#Requires -Version 5.1
<#
.SYNOPSIS
    Prépare et contrôle les serveurs d'une nouvelle agence (Active Directory, DNS, audit).
.DESCRIPTION
    Appelle dans l'ordre les fonctions du module AgenceTools.
    Si une vérification échoue, le script s'arrête avec le code de sortie 1.
.PARAMETER ConfigPath
    Chemin du fichier de configuration.
.EXAMPLE
    .\Main.ps1
.EXAMPLE
    .\Main.ps1 -WhatIf
    Simulation : affiche ce qui serait créé, sans toucher à Active Directory ni au DNS.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

# On se place dans le dossier du projet : les chemins de config.json commencent par .\
Set-Location -Path $PSScriptRoot
Import-Module -Name .\Modules\AgenceTools.psm1 -Force -ErrorAction Stop

$session = $null
try {
    # Mission 1 : vérifications avant toute modification
    $config = Get-AgenceConfig -Path $ConfigPath
    $credential = Get-AgenceCredential -Path $config.CredentialFile
    $session = Connect-AgenceDomain -Server $config.DomainControllerIP -DomainName $config.DomainName -Credential $credential

    # Mission 2 : comptes et DNS (-WhatIf est transmis aux fonctions)
    New-AgenceUsers -CsvPath $config.CsvEmployes `
        -DomainName $config.DomainName `
        -DomainDN $config.DomainDN `
        -Server $config.DomainControllerIP `
        -Credential $credential `
        -ReportDirectory $config.ReportDirectory `
        -WhatIf:$WhatIfPreference

    Add-AgenceDnsRecords -CsvPath $config.CsvServeurs `
        -ZoneName $config.DomainName `
        -CimSession $session `
        -WhatIf:$WhatIfPreference

    # Mission 3 : audit, sauf pendant une simulation
    if (-not $WhatIfPreference) {
        $resultats = Invoke-AgenceAudit -CsvPath $config.CsvServeurs `
            -DomainName $config.DomainName `
            -DomainControllerIP $config.DomainControllerIP `
            -Credential $credential `
            -ReportDirectory $config.ReportDirectory `
            -DiskWarningThresholdGB $config.DiskWarningThresholdGB

        $resultats | Format-Table -Property Serveur, IP, DNS, Ping, WinRM, RDP, DisqueLibreGo, StatutDisque, ServiceDNS, ServiceNTDS, Statut -AutoSize
    }
}
catch {
    Write-AgenceLog -Message $_.Exception.Message -Level ERREUR
    exit 1
}
finally {
    # La session est toujours fermée, même après une erreur ou une simulation
    if ($session) { Remove-CimSession -CimSession $session -WhatIf:$false }
}
