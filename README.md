# Outil de déploiement d'agence (PowerShell)

Examen pratique PowerShell, Bachelor 3 - Aaron Chatiron.

Cet outil se lance depuis un poste Windows 11 **hors domaine**. Il fait trois choses, dans cet ordre :

1. **Vérifier** la configuration, les identifiants et l'accès au contrôleur de domaine.
2. **Créer** les OU et les comptes dans Active Directory, puis les enregistrements DNS des serveurs.
3. **Contrôler** le réseau et les serveurs, puis enregistrer un rapport CSV.

## Contenu du dépôt

| Fichier | Rôle |
|---|---|
| `Main.ps1` | Script principal : il appelle les fonctions dans l'ordre |
| `Modules/AgenceTools.psm1` | Toutes les fonctions |
| `config.json` | Paramètres : adresse du DC, domaine, chemins, seuil disque |
| `Data/employes.csv` | Employés à créer |
| `Data/serveurs.csv` | Serveurs à déclarer dans le DNS et à contrôler |
| `Captures/` | Captures d'écran des tests |

Les dossiers `Logs/` (journal) et `Reports/` (rapports) sont créés par l'outil et ne sont pas dans Git.

## Prérequis

Commandes à lancer une seule fois, dans **Windows PowerShell 5.1 en administrateur**, sur le poste Windows 11.

**1. Outils RSAT** (modules ActiveDirectory et DnsServer, connexion Internet nécessaire, compter jusqu'à 25 minutes par outil) :

```powershell
Add-WindowsCapability -Online -Name Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0
Add-WindowsCapability -Online -Name Rsat.Dns.Tools~~~~0.0.1.0
```

**2. WinRM et TrustedHosts.** Le poste n'est pas dans le domaine : il doit donc déclarer les serveurs comme machines de confiance.

```powershell
Start-Service WinRM
Set-Item WSMan:\localhost\Client\TrustedHosts -Value '172.18.96.2,172.18.96.20,172.18.96.21'
```

Sur Windows Server, WinRM est déjà actif par défaut (sinon : `Enable-PSRemoting -Force`).

**3. Adapter `config.json` et `Data/serveurs.csv`** si vos adresses IP sont différentes.

## Utilisation

```powershell
# Autoriser les scripts dans cette fenêtre seulement
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass

.\Main.ps1 -WhatIf                         # simulation : rien n'est créé dans AD ni dans le DNS
.\Main.ps1                                 # exécution complète
.\Main.ps1 -ConfigPath C:\Autre\config.json   # autre configuration
```

Au premier lancement, le script demande le compte administrateur du domaine (exemple : `LAB\Administrator`) et propose de l'enregistrer.

Les chemins de `config.json` qui commencent par `.\` partent du dossier du projet.

Si un prérequis manque, le script affiche l'erreur et s'arrête avec le code `1`. On peut le relancer sans risque : ce qui existe déjà n'est pas recréé.

Le contrôle d'un serveur éteint prend environ une minute : c'est le délai d'attente de `Test-NetConnection`.

## Fonctions principales

| Fonction | Rôle |
|---|---|
| `Get-AgenceConfig` | Lit et vérifie `config.json` et les CSV, crée le dossier des rapports |
| `Get-AgenceCredential` | Importe les identifiants chiffrés, ou les demande |
| `Connect-AgenceDomain` | Teste Active Directory et ouvre la CimSession |
| `New-AgenceUsers` | Crée les OU et les comptes (`-WhatIf` possible) |
| `Add-AgenceDnsRecords` | Crée les enregistrements A (`-WhatIf` possible) |
| `Invoke-AgenceAudit` | Teste DNS, ping, ports, disque et services, puis crée le rapport |

L'aide de chaque fonction s'affiche avec `Get-Help` :

```powershell
Import-Module .\Modules\AgenceTools.psm1
Get-Help New-AgenceUsers -Full
```

## Statuts du rapport

Le rapport `Audit_Agence_AAAAMMJJ_HHmm.csv` utilise le point-virgule et s'ouvre directement dans Excel.

| Statut | Signification |
|---|---|
| `OK` | Tout est normal |
| `ALERTE` | DNS incorrect, WinRM fermé, service arrêté ou espace libre sur C: sous le seuil |
| `INJOIGNABLE` | Ni ping, ni WinRM |
| `ERREUR` | Le contrôle n'a pas pu aller au bout (détail dans le journal) |

## Tests réalisés

Tests faits avec deux machines virtuelles : `DC01` (Windows Server 2022, domaine `lab.local`) et un poste Windows 11 hors domaine. Les serveurs `srv-agence-app` et `srv-agence-data` n'existent pas dans ce labo : ils apparaissent donc `INJOIGNABLE` dans l'audit.

**1. Simulation avec `-WhatIf`** : rien n'est créé.

![Simulation](Captures/01-simulation-whatif.png)

**2. Première exécution** : création des OU, des comptes et des enregistrements DNS, puis audit.

![Exécution complète](Captures/02-execution-complete.png)

**3. Deuxième exécution** : tout existe déjà, rien n'est recréé.

![Relance](Captures/03-relance-idempotence.png)

**4. Vérification** dans Active Directory, le DNS et le rapport. `pwdLastSet = 0` signifie que le mot de passe doit être changé à la première connexion.

![Vérification](Captures/04-verification-ad-dns-rapport.png)

**5. Configuration incorrecte** : message clair et arrêt avec le code 1.

![Erreurs](Captures/05-arret-sur-erreur.png)

## Limites connues

- Deux employés qui ont la même initiale et le même nom donnent le même identifiant (`pnom`). Le second est alors considéré comme déjà existant et n'est pas créé : il faut le créer à la main.
- Un nom avec une apostrophe, ou un identifiant de plus de 20 caractères, n'est pas géré : l'erreur est écrite dans le journal et le script passe au suivant.
- Les accents sont gardés dans l'identifiant : `Éloïse De Alméida` donne `édealméida`. Active Directory l'accepte.

## Sécurité

- Aucun mot de passe n'est écrit dans le code, le journal ou le dépôt.
- Les identifiants sont enregistrés avec `Export-Clixml` : le fichier est chiffré et lisible seulement par le même utilisateur, sur le même poste.
- Chaque nouvel employé reçoit un mot de passe aléatoire différent, à changer à la première connexion. Il est enregistré, chiffré, dans `Reports/MotDePasse_<identifiant>.xml`. Pour le lire :

```powershell
$compte = Import-Clixml .\Reports\MotDePasse_hdavid.xml
$compte.GetNetworkCredential().Password
```

- Ces fichiers `.xml` sont exclus du dépôt par `.gitignore`. Il faut les supprimer une fois les mots de passe transmis.
