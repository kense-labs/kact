--------------------------- MODULE SideloadPipeline ---------------------------
EXTENDS Naturals

CONSTANT MaxOps

VARIABLES
    authState,      \* 0=logged_out, 1=anisette_ready, 2=srp, 3=two_factor, 4=authenticated
    anisetteReady,  \* BOOLEAN
    step,           \* 0=idle, 1=validate, 2=quota, 3=sign, 4=pairing, 5=install, 6=done, 7=failed
    archiveSafe,    \* BOOLEAN (zip-slip & plist checked)
    shaVerified,    \* BOOLEAN (SHA-256 verified)
    activeApps,     \* 0..3 (Free Apple ID active app cap)
    appIds7d,       \* 0..10 (Free Apple ID 7-day App ID cap)
    certs,          \* 0..2 (Max Apple dev certificates)
    installed,      \* BOOLEAN
    ops             \* 0..MaxOps

vars == <<authState, anisetteReady, step, archiveSafe, shaVerified, activeApps, appIds7d, certs, installed, ops>>

Init ==
    /\ authState = 0
    /\ anisetteReady = FALSE
    /\ step = 0
    /\ archiveSafe = FALSE
    /\ shaVerified = FALSE
    /\ activeApps = 0
    /\ appIds7d = 0
    /\ certs = 0
    /\ installed = FALSE
    /\ ops = 0

FetchAnisette ==
    /\ ops < MaxOps
    /\ authState = 0
    /\ authState' = 1
    /\ anisetteReady' = TRUE
    /\ ops' = ops + 1
    /\ UNCHANGED <<step, archiveSafe, shaVerified, activeApps, appIds7d, certs, installed>>

SrpAndTwoFactor ==
    /\ ops < MaxOps
    /\ authState = 1
    /\ anisetteReady
    /\ authState' = 3
    /\ ops' = ops + 1
    /\ UNCHANGED <<anisetteReady, step, archiveSafe, shaVerified, activeApps, appIds7d, certs, installed>>

CompleteAuth ==
    /\ ops < MaxOps
    /\ authState = 3
    /\ anisetteReady
    /\ authState' = 4
    /\ ops' = ops + 1
    /\ UNCHANGED <<anisetteReady, step, archiveSafe, shaVerified, activeApps, appIds7d, certs, installed>>

Logout ==
    /\ ops < MaxOps
    /\ authState > 0
    /\ step \in {0, 6, 7}
    /\ authState' = 0
    /\ anisetteReady' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<step, archiveSafe, shaVerified, activeApps, appIds7d, certs, installed>>

ValidateDownload ==
    /\ ops < MaxOps
    /\ step \in {0, 6, 7}
    /\ step' = 1
    /\ archiveSafe' = TRUE
    /\ shaVerified' = TRUE
    /\ installed' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<authState, anisetteReady, activeApps, appIds7d, certs>>

RejectTamperedArchive ==
    /\ ops < MaxOps
    /\ step \in {0, 1}
    /\ step' = 7
    /\ archiveSafe' = FALSE
    /\ shaVerified' = FALSE
    /\ installed' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<authState, anisetteReady, activeApps, appIds7d, certs>>

CheckQuotaAndSign ==
    /\ ops < MaxOps
    /\ step = 1
    /\ authState = 4
    /\ archiveSafe
    /\ shaVerified
    /\ activeApps < 3
    /\ appIds7d < 10
    /\ step' = 3
    /\ certs' = IF certs < 2 THEN certs + 1 ELSE certs
    /\ ops' = ops + 1
    /\ UNCHANGED <<authState, anisetteReady, archiveSafe, shaVerified, activeApps, appIds7d, installed>>

StagePairingAndInstall ==
    /\ ops < MaxOps
    /\ step = 3
    /\ authState = 4
    /\ archiveSafe
    /\ shaVerified
    /\ step' = 5
    /\ ops' = ops + 1
    /\ UNCHANGED <<authState, anisetteReady, archiveSafe, shaVerified, activeApps, appIds7d, certs, installed>>

CompleteInstall ==
    /\ ops < MaxOps
    /\ step = 5
    /\ archiveSafe
    /\ shaVerified
    /\ activeApps < 3
    /\ appIds7d < 10
    /\ step' = 6
    /\ activeApps' = activeApps + 1
    /\ appIds7d' = appIds7d + 1
    /\ installed' = TRUE
    /\ ops' = ops + 1
    /\ UNCHANGED <<authState, anisetteReady, archiveSafe, shaVerified, certs>>

DoneStutter ==
    /\ ops = MaxOps
    /\ UNCHANGED vars

Next ==
    \/ FetchAnisette
    \/ SrpAndTwoFactor
    \/ CompleteAuth
    \/ Logout
    \/ ValidateDownload
    \/ RejectTamperedArchive
    \/ CheckQuotaAndSign
    \/ StagePairingAndInstall
    \/ CompleteInstall
    \/ DoneStutter

Spec == Init /\ [][Next]_vars

ValidStateRanges ==
    /\ authState \in 0..4
    /\ step \in 0..7
    /\ activeApps \in 0..3
    /\ appIds7d \in 0..10
    /\ certs \in 0..2

InstallRequiresSafeVerifiedArchive ==
    installed => (archiveSafe /\ shaVerified)

FreeQuotaNeverExceeded ==
    activeApps <= 3 /\ appIds7d <= 10 /\ certs <= 2

SignRequiresAuthAndSafeArchive ==
    (step \in {3, 4, 5}) => (authState = 4 /\ archiveSafe /\ shaVerified)

AuthRequiresAnisette ==
    (authState = 4) => anisetteReady

=============================================================================
