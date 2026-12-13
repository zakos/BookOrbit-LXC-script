# BookOrbit LXC script (Proxmox VE)

[Proxmox VE community-scripts](https://github.com/community-scripts/ProxmoxVE) stílusú script, ami egy Debian 13 LXC konténerbe natívan (Docker nélkül) telepíti a [BookOrbit](https://github.com/bookorbit/bookorbit)-ot, a legfrissebb GitHub release forrásából buildelve.

## Telepítés

A Proxmox host shelljén:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/zakos/BookOrbit-LXC-script/main/ct/bookorbit.sh)"
```

A telepítés végén a BookOrbit itt érhető el: `http://<konténer-IP>:3000`.
Az első indításkor a beállító varázsló egy egyszer használatos tokent kér. Ez a konténerben van:

```bash
cat ~/bookorbit.creds
```

### Alapértelmezett erőforrások

| | |
|---|---|
| OS | Debian 13 (unprivileged) |
| CPU | 2 mag |
| RAM | 4096 MB (a build miatt kell ennyi; futás közben kevesebb is elég) |
| Lemez | 10 GB |

Ezek a szokásos módon felülírhatók, pl. `var_ram=6144 var_disk=20 bash -c "$(curl ...)"`.

## Mit telepít

- **PostgreSQL 18 + pgvector** (`bookorbit` adatbázis, a `uuid-ossp`, `pg_trgm`, `unaccent` és `vector` extensionökkel)
- **Node.js 26** + a BookOrbit `package.json`-jában rögzített pnpm verzió (corepackkel)
- **ffmpeg, poppler-utils, fonts-liberation, djvulibre-bin**: hangoskönyvek, PDF-borítók és DjVu támogatás
- **Python venv** a Kobo metaadat-forráshoz (`cloudscraper`)
- **kepubify** (a BookOrbit csomagolja) a Kobo szinkronhoz, és a KOReader plugin

A build a hivatalos `Dockerfile` lépéseit követi: kliens + szerver build, aztán `pnpm deploy --prod`. A futtatott alkalmazás így ugyanazt az elrendezést kapja, mint a hivatalos Docker image, csak a production függőségekkel. A forrást és a pnpm cache-t a build után törli. Az opcionális read-aloud worker nem kerül telepítésre.

## Fájlok a konténerben

| Útvonal | Tartalom |
|---|---|
| `/opt/bookorbit` | az alkalmazás (frissítéskor lecserélődik) |
| `/opt/bookorbit-data` | alkalmazásadatok (borítók, book dock, stb.) |
| `/opt/bookorbit-books` | javasolt könyvtármappa (ide érdemes bind mountolni) |
| `/etc/bookorbit/bookorbit.env` | konfiguráció és secretek (`APP_URL`, kulcsok, stb.) |
| `~/bookorbit.creds` | adatbázis-jelszó és setup token |

A szolgáltatás `bookorbit` nevű rendszerfelhasználóként fut (nem rootként):

```bash
systemctl status bookorbit
journalctl -u bookorbit -f
```

Ha reverse proxy mögé kerül, vagy domainnel éred el, állítsd át az `APP_URL`-t az `/etc/bookorbit/bookorbit.env` fájlban, aztán `systemctl restart bookorbit`.

### Könyvtár a hostról (bind mount)

```bash
# a Proxmox hoston
pct set <CTID> -mp0 /tank/books,mp=/opt/bookorbit-books
```

Unprivileged konténerben a `bookorbit` felhasználó a hoston eltolt UID-ként látszik (100000 + a konténerbeli UID). A konténerbeli UID így kérdezhető le: `pct exec <CTID> -- id -u bookorbit`. Ha a BookOrbitnak írnia kell a könyvfájlokba (metaadat visszaírás), a hoston ennek az eltolt UID-nek adj jogot a mappára. Csak olvasható könyvtárnál (NFS/SMB) elég az olvasási jog, és a BookOrbitban kapcsold be a **Read-only library** opciót.

## Frissítés

A konténer konzoljában:

```bash
update
```

Ez lefuttatja a `ct/bookorbit.sh` frissítő részét ebből a repóból. Ha van új BookOrbit release, az új verzió a futó mellett buildelődik, és csak a sikeres build után cserélődik le (a szolgáltatás csak erre a rövid időre áll le). Az adatbázis-migrációk indításkor automatikusan lefutnak.

## Eltérések az upstream `community-scripts/ProxmoxVE` BookOrbit scripttől

A hivatalos community-scripts repóban is van már BookOrbit script. Ez a változat a következőkben tér el tőle:

- **Node.js 26**: ugyanaz, amivel a BookOrbit Docker image és CI is épül (az upstream 24-et használ)
- **PostgreSQL 18**, mint a hivatalos `docker-compose.yml`-ben (az upstream 16-ot)
- **`fonts-liberation` és `djvulibre-bin`**: ezek nélkül a nem beágyazott betűtípusú PDF-borítók üresek, és a DjVu nem működik
- **csak production függőségek** (`pnpm deploy --prod`), a read-aloud worker nehéz függőségei nélkül
- **titkosítási kulcsok** (`EMAIL_`, `MIGRATION_`, `BOOK_REQUEST_`, `AI_ENCRYPTION_KEY`) generálása, így a letöltőkliens, indexer, SMTP és AI kulcsok rögtön menthetők
- **dedikált `bookorbit` felhasználó** root helyett, és a konfig az `/etc/bookorbit` alatt, külön az alkalmazás könyvtárától
- **frissítés minimális leállással**: a build a futó verzió mellett megy, és a csere csak sikeres build után történik meg

## Fejlesztés / fork

A `ct/bookorbit.sh` a `COMMUNITY_SCRIPTS_URL` alapján tölti le az install scriptet. Alapból ez ennek a repónak a `main` ága. Másik ág vagy fork teszteléséhez:

```bash
COMMUNITY_SCRIPTS_URL=https://raw.githubusercontent.com/<user>/<repo>/<branch> \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/<user>/<repo>/<branch>/ct/bookorbit.sh)"
```

A közös függvényeket (`build.func`, `setup_nodejs`, `setup_postgresql`, stb.) a [community-scripts/core](https://github.com/community-scripts/core) adja.
