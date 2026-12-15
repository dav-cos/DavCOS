# DavCOS

DavCOS è una distribuzione Linux personalizzata basata su **Bazzite DX**, **Universal Blue** e **bootc**.

## Varianti e immagini

| Immagine | Destinazione | Tag |
|---|---|---|
| `ghcr.io/dav-cos/davcos` | AMD / Mesa | `develop` da `dev`, `latest` da `main` |
| `ghcr.io/dav-cos/davcos-nvidia` | NVIDIA | `develop` da `dev`, `latest` da `main` |

Entrambe derivano da `ghcr.io/ublue-os/bazzite-dx:stable`. La variante NVIDIA integra i driver attraverso Universal Blue AKMODS NVIDIA Open, selezionando una build compatibile con il kernel della base. Il tag `stable` è una promozione manuale dal branch `main`.

## Workflow GitHub Actions

- **Build DavCOS images**: costruisce e pubblica le immagini OCI su GHCR.
- **Build DavCOS disk images**: genera le immagini disco previste, inclusi i QCOW2.
- **Build DavCOS Live ISO**: genera manualmente una Live ISO KDE; l'input `variant` sceglie il payload AMD o NVIDIA da installare.

La Live ISO usa un ambiente live comune AMD/Mesa. Il payload selezionato viene incorporato per l'installazione tramite Anaconda. La configurazione dell'installer usa BTRFS.

## Live ISO e pubblicazione MEGA

Avvia **Build DavCOS Live ISO** dalla scheda Actions, scegliendo `amd` oppure `nvidia`. ISO e checksum SHA-256 sono conservati come artefatto GitHub per 7 giorni.

Il caricamento MEGA è attivo quando il workflow viene eseguito da `dev` oppure da `main`. La destinazione dipende automaticamente dal branch:

- `dev` → `DavCOS/develop/`, con nomi `DavCOS-amd-develop-Live.iso` e `DavCOS-nvidia-develop-Live.iso` (più i rispettivi file `.sha256`).
- `main` → `DavCOS/latest/`, con nomi `DavCOS-amd-latest-Live.iso` e `DavCOS-nvidia-latest-Live.iso` (più i rispettivi file `.sha256`).

Ogni run aggiorna soltanto la variante selezionata nella cartella del proprio branch/tag, senza modificare l'altra variante né i file dell'altro branch. Il workflow carica prima file temporanei, ne verifica le dimensioni remote e poi li sposta sui nomi stabili. I link MEGA sono riportati nel riepilogo della run GitHub Actions.

Configurare in **Settings → Secrets and variables → Actions** questi repository secrets:

- `MEGA_USER`
- `MEGA_PASS_OBSCURED` (password nel formato obscured di rclone)
- `MEGA_SESSION_ID`
- `MEGA_MASTER_KEY`

Non inserire mai questi valori nel repository o nei log. La sessione salvata permette a rclone di autenticarsi senza un inserimento interattivo del codice 2FA.

Il backend MEGA di rclone non fornisce hash remoti: il workflow controlla le dimensioni e carica il checksum SHA-256 come file separato. Dopo il download, verifica l'ISO con:

```bash
sha256sum --check DavCOS-amd-latest-Live.iso.sha256
```

Per l'ISO NVIDIA usa il corrispondente file `.sha256`. Per le build di sviluppo, sostituisci `latest` con `develop` nel nome del file.

## Documentazione

Per i dettagli tecnici su immagini, AKMODS, BTRFS, build locali, installer e validazione, consulta [docs/DAVCOS-IMPLEMENTATION.md](docs/DAVCOS-IMPLEMENTATION.md).

## Stato

La pipeline ha generato con successo una Live ISO. Questo non dimostra ancora che l'ISO avvii correttamente, che Anaconda completi l'installazione o che il sistema funzioni su hardware reale. Queste verifiche restano da eseguire.
