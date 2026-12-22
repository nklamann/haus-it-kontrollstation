# haus-it-kontrollstation

Baut die Ansible-Kontrollstation auf: eine Debian-13-VM in VirtualBox. Die Konfiguration der Haus-IT selbst liegt im Repo `haus-it-ansible`. Fachliche Beschreibung in obsidian://open?vault=Haus-IT&file=Betriebsprozesse%2F%C3%84nderungen%20durchf%C3%BChren%2FDie%20zentrale%20Kontrollstation%20(Ansible).md

Dieses Repo ist öffentlich. Es enthält keine Secrets, nur Skripte und die öffentlichen Schlüssel der beiden SSH-CAs. Damit lässt es sich auf einer frischen VM ohne Anmeldung klonen.

## Vertrauensmodell

* **User-CA** (`haus-it-user-ca`): bestätigt, wer sich anmelden darf. Ein Zertifikat nennt Principals; sshd lässt die Anmeldung an einem Konto zu, wenn ein Principal so heißt wie das Konto. Gilt für die Kontrollstation (Principal `entwickler`) und für die verwalteten Hosts (Principal `ansible` und persönliche Konten).
* **Host-CA** (`haus-it-host-ca`): bestätigt, dass ein Host der ist, für den er sich ausgibt. Ersetzt einzelne Einträge in `known_hosts`.
* Getrennt, weil die Schlüssel verschieden geschützt werden: Der private Schlüssel der User-CA bleibt offline in KeePassXC. Der der Host-CA darf in ansible-vault liegen, damit Ansible Host-Zertifikate beim Aufbau eines Hosts selbst signiert. Wer ihn erbeutet, kann sich als Host ausgeben, aber nirgends anmelden.
* KeePassXC-Datenbank: liegt auf Windows, die VM sieht sie über einen gemeinsamen Ordner (siehe Gemeinsamer Ordner für KeePassXC).
* Zertifikate gelten 13 Wochen. Ein verlorener Schlüssel ist damit spätestens nach drei Monaten wertlos.

## Prozess: SSH-CAs anlegen (einmalig, Windows)

```powershell
ssh-keygen -t ed25519 -f haus-it-user-ca -C "Haus-IT SSH User-CA"
ssh-keygen -t ed25519 -f haus-it-host-ca -C "Haus-IT SSH Host-CA"
```

* Jeweils mit Passphrase. Die privaten Schlüssel (`haus-it-user-ca`, `haus-it-host-ca`) als Anhang in KeePassXC ablegen, die Dateien danach löschen.
* `haus-it-user-ca.pub` und `haus-it-host-ca.pub` unverändert in dieses Repo legen.
* Den privaten Schlüssel der Host-CA bekommt später zusätzlich ansible-vault in `haus-it-ansible`.

## Prozess: Signieren mit der User-CA

Zum Signieren muss der private Schlüssel kurz als Datei vorliegen:

1. `haus-it-user-ca` aus KeePassXC in ein Arbeitsverzeichnis exportieren.
2. Signieren (persönliches Zertifikat oder Konto `ansible`, siehe unten).
3. `haus-it-user-ca` wieder löschen.

## Prozess: Persönliches Zertifikat (Windows, alle 3 Monate)

`<schlüssel>` ist der Name des persönlichen privaten Schlüssels in `$HOME\.ssh` (der Pfad aus `IdentityFile`). OpenSSH erwartet daneben:

* `<schlüssel>.pub`: öffentlicher Schlüssel im OpenSSH-Format. Fehlt er (z. B. nur `.public` aus PuTTY vorhanden), aus dem privaten erzeugen:

  ```powershell
  ssh-keygen -y -f $HOME\.ssh\<schlüssel> | Set-Content -Encoding ascii $HOME\.ssh\<schlüssel>.pub
  ```

  Nicht mit `>` umleiten: Windows PowerShell 5.1 schreibt dann UTF-16, das liest OpenSSH nicht.

* `<schlüssel>-cert.pub`: das Zertifikat. `ssh-keygen -s` legt es neben `<schlüssel>.pub` an:

  ```powershell
  ssh-keygen -s haus-it-user-ca -I <person> -n entwickler,<konto> -V +13w $HOME\.ssh\<schlüssel>.pub
  ```

`<person>` ist ein kurzer, eindeutiger Name für die Person, bei mehreren Schlüsseln mit Gerät (z. B. `norbert-pelikan`). Er erscheint im Log von sshd und zeigt, wer sich angemeldet hat. `-n` nennt die Principals, also die Konten, an denen sich die Person anmelden darf: `entwickler` für die Kontrollstation, `<konto>` für das persönliche Konto auf den verwalteten Hosts (z. B. `norbert`, wie in `base_users` in haus-it-ansible). Ohne `<konto>` ist auf den Hosts keine persönliche Anmeldung möglich.

Prüfen: `ssh-keygen -L -f $HOME\.ssh\<schlüssel>-cert.pub` zeigt Key ID, Principals und Gültigkeit.

Der Client muss das Zertifikat anbieten, nicht nur den Schlüssel. Sonst lehnt der Host ab (`Permission denied (publickey)`, in `ssh -v` steht `ECDSA` bzw. `ED25519` statt `…-CERT`). Zwei Wege, beide in Ordnung:

**Weg 1: ssh-agent, ohne Eintrag in `$HOME\.ssh\config`.** So arbeitet z. B. MobaXterm.

* Schlüssel samt Zertifikat in den ssh-agent laden, mit Dateinamen. `ssh-add` nimmt `<schlüssel>-cert.pub` daneben mit (`Certificate added: …`):

  ```powershell
  ssh-add -d $HOME\.ssh\<schlüssel>
  ssh-add $HOME\.ssh\<schlüssel>
  ssh-add -l
  ```

  `ssh-add -l` zeigt danach eine Zeile `(…-CERT)`.
* Zusätzlicher Schritt nach jedem neuen Zertifikat: diese Befehle wiederholen. Der Windows-ssh-agent behält Schlüssel über Neustarts und hält sonst den alten Stand (Schlüssel ohne oder mit abgelaufenem Zertifikat).
* `ssh-add` bzw. `ssh-add -d` ohne Dateinamen wirken nur auf `id_*` und lassen `<schlüssel>` unverändert.
* Konto immer angeben: `ssh <konto>@192.168.178.2`. Ohne `<konto>@` nimmt ssh den Windows-Benutzernamen, der Host meldet `Invalid user`.
* Der Client probiert alle Schlüssel aus dem ssh-agent der Reihe nach; sshd erlaubt 6 Versuche. Bei vielen Schlüsseln im ssh-agent droht `Too many authentication failures`, dann Weg 2.

**Weg 2: Einträge in `$HOME\.ssh\config`.** Mit `IdentityFile` nimmt der OpenSSH-Client `<schlüssel>-cert.pub` daneben von selbst; nach einem neuen Zertifikat ist nichts weiter zu tun.

```text
Host backup-nas
  HostName 192.168.178.2

# All hosts at fm174: personal account and certificate
Host 192.168.178.* *.fm174.intern backup-nas
  User <konto>
  IdentityFile ~/.ssh/<schlüssel>
  CertificateFile ~/.ssh/<schlüssel>-cert.pub
  IdentitiesOnly yes
```

* `Host` vergleicht mit dem Namen auf der Kommandozeile, nicht mit `HostName`. Der allgemeine Block gilt für Adresse, vollen Namen und die Kurznamen in seiner Liste.
* ssh nimmt je Einstellung den ersten passenden Wert: Der Kurzname-Eintrag liefert die Adresse, der allgemeine Block Konto und Schlüssel. Ein neuer Host braucht seinen Zweizeiler und seinen Kurznamen in der `Host`-Zeile.
* `IdentitiesOnly yes`: nur dieser Schlüssel, nicht vorher alle aus dem ssh-agent.

**Kontrollstation:** braucht in beiden Fällen einen Eintrag in `$HOME\.ssh\config`, wegen Port und `SetEnv` (OpenSSH 7.8 oder neuer, `ssh -V`):

```text
Host ansible-vm
  HostName 127.0.0.1
  Port 2222
  User entwickler
  IdentityFile ~/.ssh/<schlüssel>
  SetEnv GIT_AUTHOR_NAME="<Name>" GIT_AUTHOR_EMAIL=<Mail> GIT_COMMITTER_NAME="<Name>" GIT_COMMITTER_EMAIL=<Mail>
```

Host-CA auf Windows (einmalig): Hosts weisen sich mit einem Zertifikat der Host-CA aus. Damit Windows das prüft statt einzelner Host-Schlüssel, in `$HOME\.ssh\known_hosts` eintragen (Inhalt von `haus-it-host-ca.pub`):

```text
@cert-authority 192.168.178.*,*.fm174.intern ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAam5ihOnu4JttM5kv4N0Cd//4CBlP8Bt7VE1saFrizJ Haus-IT SSH Host-CA
```

* Die Host-CA bürgt auf Windows nur für das Heimnetz: Adressen `192.168.178.*` und Namen in `fm174.intern`.
* ssh vergleicht mit dem Namen, zu dem es verbindet; bei einem Eintrag mit `HostName` ist das die Adresse. Deshalb in den Host-Einträgen die Adresse als `HostName` angeben, dann gilt das Muster für jeden neuen Host.
* Das Host-Zertifikat nennt Kurzname, Adresse und `<host>.fm174.intern` (Ansible, `base_sshd_host_cert_principals`).
* Alte Einzeleinträge der Hosts entfernen, z. B. `ssh-keygen -R 192.168.178.2`. Sonst vertraut ssh weiter dem alten Schlüssel (`ssh -v` zeigt `No matching CA found. Retry with plain key`).

## Prozess: Schlüssel des Kontos `ansible` signieren (alle 3 Monate)

`~entwickler/.ssh/ansible_ed25519.pub` nach Windows holen, dort signieren:

```powershell
ssh-keygen -s haus-it-user-ca -I ansible-<vm> -n ansible -V +13w ansible_ed25519.pub
```

`ansible_ed25519-cert.pub` nach `~entwickler/.ssh/` zurückkopieren. Ohne gültiges Zertifikat erreicht Ansible keinen Host.

## Prozess: VM installieren

Gilt für Erstaufbau und Neubau.

1. VirtualBox: neue VM, Debian 13 netinst. Bei der Softwareauswahl nur "SSH-Server" und "Standard-Systemwerkzeuge".
2. root-Passwort setzen und in KeePassXC ablegen. Es dient nur dem Notzugang über die VirtualBox-Konsole, per SSH ist root gesperrt.
3. Der Installer verlangt zusätzlich einen Benutzer (Installationsbenutzer). Er wird am Ende entfernt.
4. Netz: NAT mit Port-Weiterleitung, nur von Windows aus erreichbar (PowerShell, VM ausgeschaltet):

   ```powershell
   VBoxManage modifyvm "<vm>" --nat-pf1 "ssh,tcp,127.0.0.1,2222,,22"
   ```

5. Nach der Installation, vor `bootstrap.sh`: im VM-Fenster „Geräte → Gasterweiterungen einlegen“. Der Bootstrap installiert die Guest Additions von dieser CD. Ohne CD überspringt er sie mit Warnung; dann CD einlegen und den Bootstrap erneut ausführen.
6. Gemeinsamen Ordner einrichten (siehe Gemeinsamer Ordner für KeePassXC).

## Prozess: Gemeinsamer Ordner für KeePassXC

Zweck: Ansible liest Schlüsselmaterial direkt aus der KeePassXC-Datenbank (`Haus-IT-technical.kdbx`) auf Windows. Damit entfällt das Hin- und Herkopieren von Schlüsseln zwischen Windows und VM.

Einrichten (VM-Einstellungen → Gemeinsame Ordner, braucht die Guest Additions):

* Ordnerpfad: eigener Windows-Ordner, der nur `Haus-IT-technical.kdbx` enthält
* Name: `keepass`
* Automatisch einbinden: ja, ohne Einbindepunkt
* Permanent: ja

In der VM:

* Eingehängt unter `/media/sf_keepass`, Eigentümer `root:vboxsf`, Rechte `0770`.
* Pfad für Ansible: `/media/sf_keepass/Haus-IT-technical.kdbx`.
* `entwickler` ist in der Gruppe `vboxsf` (Bootstrap), wirksam ab der nächsten Anmeldung.

Sicherheit:

* Alles im Ordner ist für `entwickler` und root auf der VM lesbar, auch für Werkzeuge im Terminal und in VS Code. Deshalb liegt dort nur die Datenbank, keine weiteren Schlüssel.
* Die Datenbank bleibt verschlüsselt; ihr Passwort liegt nicht im Klartext auf der VM.
* Claude Code darf `/media/sf_keepass` nicht lesen (Sperre in `haus-it-ansible/.claude/settings.json`).

## Prozess: Erstaufbau


1. Bei GitHub zwei leere Repos anlegen: `haus-it-kontrollstation` (öffentlich) und `haus-it-ansible` (privat).
2. SSH-CAs anlegen (siehe oben), falls noch nicht geschehen. Beide `.pub` liegen in diesem Repo.
3. VM installieren (siehe oben).
4. Beide Repo-Verzeichnisse von Windows in die VM kopieren (Anmeldung mit dem Passwort des Installationsbenutzers):

   ```powershell
   scp -P 2222 -r haus-it-kontrollstation haus-it-ansible <installationsbenutzer>@127.0.0.1:
   ```

5. In der VM als root:

   ```bash
   su -
   bash ~<installationsbenutzer>/haus-it-kontrollstation/bootstrap.sh
   ```

   Danach geht SSH nur noch mit Zertifikat. Die laufende Sitzung bleibt bestehen.

6. Die ausgegebenen Deploy-Keys bei GitHub eintragen, je Repo seinen eigenen (Settings, Deploy keys, mit Schreibzugriff).
7. Als root die Verzeichnisse an `entwickler` übergeben:

   ```bash
   mv ~<installationsbenutzer>/haus-it-kontrollstation ~<installationsbenutzer>/haus-it-ansible ~entwickler/
   chown -R entwickler: ~entwickler/haus-it-kontrollstation ~entwickler/haus-it-ansible
   ```

8. Von Windows aus `ssh ansible-vm` (der Git-Autor kommt per `SetEnv`), dann je Repo ein frisches Git-Repo anlegen und pushen. Ein `.git` von Windows wird verworfen, es enthält Windows-Einstellungen.

   ```bash
   for repo in haus-it-kontrollstation haus-it-ansible; do
     cd ~/$repo
     rm -rf .git
     git init
     git add -A
     git commit -m "Erster Stand"
     git remote add origin git@github-$repo:<konto>/$repo.git
     git push -u origin main
   done
   ```

9. Beide Repo-Verzeichnisse auf Windows löschen, sobald der Push bei GitHub angekommen ist.
10. Schlüssel des Kontos `ansible` signieren (siehe oben).
11. Arbeitsumgebung von Ansible einrichten: README von `haus-it-ansible`.
12. Installationsbenutzer entfernen: `deluser --remove-home <installationsbenutzer>`.

### Ergebnis von `bootstrap.sh`

* Benutzer `entwickler` (personenunabhängig), Anmeldung nur per SSH-Zertifikat der User-CA mit Principal `entwickler`.
* Kein Passwort-Login und kein Root-Login per SSH.
* VirtualBox Guest Additions (von der eingelegten CD), `entwickler` in der Gruppe `vboxsf` für gemeinsame Ordner. Wirkt nach Neustart bzw. neuer Anmeldung. Compiler und Kernel-Header bleiben installiert, damit die Module nach Kernel-Updates neu gebaut werden.
* `vault-unlock`, `vault-lock`, `vault-pass` in `/usr/local/bin`: das Vault-Passwort liegt nur im Kernel-Keyring, 12 Stunden lang.
* `vault-pass-none` in `/usr/local/bin`: Platzhalter-Passwort für Prüfungen ohne Entschlüsselung (Syntaxcheck, ansible-lint), siehe README von `haus-it-ansible`.
* `kdbx-unlock`, `kdbx-lock`, `kdbx-pass` in `/usr/local/bin`: das Masterpasswort der KeePassXC-Datenbank liegt nur im Kernel-Keyring, 15 Minuten lang.
* Git ohne festen Autor: der Autor kommt per `SetEnv` vom SSH-Client der jeweiligen Person.
* Shell-Komfort für `entwickler` (siehe Kommandozeile).
* Schlüssel von `entwickler` in `~/.ssh`:
  * `deploy_haus-it-kontrollstation` und `deploy_haus-it-ansible`: je ein Deploy-Key, über die Host-Aliase `github-haus-it-kontrollstation` und `github-haus-it-ansible`. GitHub erlaubt einen Deploy-Key nur für ein Repo.
  * `ansible_ed25519`: für das Konto `ansible` auf den verwalteten Hosts.
* `known_hosts` von `entwickler` vertraut allen Hosts mit einem Zertifikat der Host-CA.

Nicht Teil des Bootstraps: Ansible selbst (das Repo `haus-it-ansible` bringt sein venv mit) und das Klonen der Repos.

### VSCode einmalig einrichten
Einmalig einrichten:

Auf Windows die Erweiterung „Remote - SSH“ (Microsoft) installieren.
F1 → „Remote-SSH: Connect to Host…“ → ansible-vm (Eintrag aus ~/.ssh/config mit Zertifikat und SetEnv).
Ordner ~/haus-it-ansible öffnen, „File → Add Folder to Workspace…“ → ~/haus-it-kontrollstation, „File → Save Workspace As…“ → ~/haus-it.code-workspace (im Home, nicht in einem Repo).
Erweiterungen mit „Install in SSH: ansible-vm“ installieren:
Ansible (Red Hat), bringt YAML (Red Hat) mit.
Python (Microsoft).
ShellCheck (timonwong), optional.
F1 → „Python: Select Interpreter“ → ~/haus-it-ansible/.venv/bin/python. Die Ansible-Erweiterung nutzt dann ansible und ansible-lint aus dem venv.
Täglich:

## Prozess: Neubau auf Windows-Rechner

Die VM wird nicht gesichert. Alles Nötige liegt bei GitHub und in KeePassXC; ein Neubau ersetzt die Wiederherstellung.

1. VM installieren (siehe oben), root-Passwort aus KeePassXC.
2. In der VirtualBox-Konsole als root anmelden, dieses Repo per https klonen und das Skript aufrufen:

   ```bash
   apt-get install -y git
   git clone https://github.com/<konto>/haus-it-kontrollstation.git /root/haus-it-kontrollstation
   bash /root/haus-it-kontrollstation/bootstrap.sh
   ```

3. Die neuen Deploy-Keys bei GitHub eintragen und die alten der vorigen VM löschen.
4. Auf Windows den alten Host-Schlüssel der VM vergessen, sonst warnt SSH vor einem geänderten Host:

   ```powershell
   ssh-keygen -R "[127.0.0.1]:2222"
   ```

5. `ssh ansible-vm`, dann beide Repos klonen:

   ```bash
   git clone git@github-haus-it-kontrollstation:<konto>/haus-it-kontrollstation.git
   git clone git@github-haus-it-ansible:<konto>/haus-it-ansible.git
   sudo rm -rf /root/haus-it-kontrollstation
   ```

6. Schlüssel des Kontos `ansible` signieren (siehe oben).
7. Arbeitsumgebung von Ansible einrichten: README von `haus-it-ansible`.
8. Installationsbenutzer entfernen: `sudo deluser --remove-home <installationsbenutzer>`.

## Prozess: Bootstrap ändern

1. In der VM `~/haus-it-kontrollstation` bearbeiten (VS Code), committen, pushen.
2. Anwenden: `sudo bash ~/haus-it-kontrollstation/bootstrap.sh`. Das Skript ist idempotent.

`~/.ssh/config` schreibt das Skript nur, wenn sie fehlt. Änderungen daran von Hand nachziehen.

## Prozess: Guest Additions aktualisieren (nach VirtualBox-Update)

Der Bootstrap installiert sie nur, wenn sie fehlen. Für eine neue Version:

1. Im VM-Fenster „Geräte → Gasterweiterungen einlegen“.
2. Installieren und neu starten:

   ```bash
   sudo mount -o ro /dev/sr0 /mnt
   sudo sh /mnt/VBoxLinuxAdditions.run --nox11
   sudo umount /mnt
   sudo reboot
   ```

## Prozess: Person hinzufügen oder entfernen

* Hinzufügen: persönliches Zertifikat für den Schlüssel der Person signieren (siehe oben). Auf der VM ändert sich nichts.
* Entfernen: kein neues Zertifikat mehr ausstellen. Das letzte gilt bis zu seinem Ablauf weiter (höchstens 13 Wochen); eine Sperrliste ist auf der VM nicht eingerichtet. Muss der Zugang sofort enden: Neubau mit einer neuen User-CA.

## Prozess: Notzugänge

Mit `AuthorizedKeysFile none` gibt es keinen SSH-Zugang an der CA vorbei. Das ist gewollt. Notzugänge gehen deshalb über die Konsole, nicht über SSH.

Kontrollstation:

* **VirtualBox-Konsole, root mit Passwort** aus KeePassXC. Erste Wahl, z. B. wenn das persönliche Zertifikat abgelaufen ist und die CA gerade nicht greifbar ist, oder sshd nicht startet.
* **GRUB, ohne Passwort:** beim Start im GRUB-Menü `e`, an die Zeile mit `linux` ` init=/bin/bash` anhängen, `Strg+X`. Es startet eine root-Shell ohne Anmeldung; Dateisystem mit `mount -o remount,rw /` beschreibbar machen. Wer das VirtualBox-Fenster bedienen kann, hat damit vollen Zugriff, ein Passwort schützt hier nicht.
* **Platte einhängen:** die `.vdi` in einer anderen VM oder eine Rettungs-ISO in dieser VM. Umständlich, nur wenn die VM nicht mehr startet und Daten darauf noch gebraucht werden.
* **Neubau:** immer möglich, solange GitHub und KeePassXC erreichbar sind.

Verwaltete Hosts:

* **Konsole** des Hypervisors bzw. des Anbieters (Proxmox, Hetzner Cloud) mit dem root-Passwort des Hosts.
* Abgelaufenes Zertifikat des Kontos `ansible`: neu signieren (siehe oben), kein Notzugang nötig.

CA-Schlüssel:

* Verloren oder unbrauchbar: neue CA anlegen, alle Zertifikate neu ausstellen, die `.pub` in diesem Repo und in `haus-it-ansible` ersetzen, Bootstrap und Ansible erneut ausführen. Bis dahin hilft nur die Konsole.
* KeePassXC selbst ist damit der wichtigste Baustein: seine Sicherung entscheidet, ob ein Neubau möglich ist.

## Alltagsarbeit mit der Kontrollstation
### Kommandozeile

Gearbeitet wird in VS Code (Remote-SSH). Ansible, Git und `vault-unlock` laufen dabei im Terminal von VS Code: einer bash als `entwickler` auf der VM. Deshalb bringt der Bootstrap etwas Komfort mit (`shell/bashrc`, nach `/usr/local/share/haus-it/bashrc`, eingebunden am Ende von `~/.bashrc`):

* Prompt: `entwickler@vm:~/haus-it-ansible (main *) [venv] [vault] [kdbx] $`
  * Git-Branch mit Zustand (`*` geändert, `%` unversioniert, `<`/`>` hinter bzw. vor GitHub).
  * `[venv]`, wenn ein venv aktiv ist.
  * `[vault]`, solange das Vault-Passwort im Keyring liegt.
  * `[kdbx]`, solange das KeePass-Masterpasswort im Keyring liegt.
* `ANSIBLE_KEEPASS_SOCKET` legt den Socket des KeePass-Lookups von Ansible in `$XDG_RUNTIME_DIR` statt nach `/tmp`.
* Das `.venv` eines Repos wird beim Wechsel in das Repo aktiviert und beim Verlassen deaktiviert; `source .venv/bin/activate` entfällt.
* Ergänzung per Tab für Ansible, Git, SSH (`bash-completion`).
* History mit 10 000 Einträgen und Zeitstempel, sofort geschrieben, damit mehrere Terminals sie teilen.
* Editor: im Terminal von VS Code ist es VS Code (z. B. für Commit-Nachrichten), sonst nano.
* `ll` für `ls -lA`.

Änderungen in `shell/bashrc`, dann den Bootstrap erneut ausführen (Prozess: Bootstrap ändern) und ein neues Terminal öffnen.

### Arbeiten mit VS Code
Beide Repos liegen in einem Workspace, VS Code läuft per Remote-SSH auf der VM.

Workspace öffnen („File → Open Recent“).
Terminal (Strg+`) im Ordner haus-it-ansible, das venv ist aktiv.
vault-unlock, der Prompt zeigt [vault].
Bearbeiten, prüfen mit z. B. ansible-playbook playbooks/site.yml --limit nas --check --diff.
Committen in der Source-Control-Ansicht (Strg+Shift+G), sie zeigt beide Repos getrennt.
Hinweise:

Mehrere Terminals teilen die History.
ansible-vault edit … öffnet VS Code; gespeichert und verschlüsselt wird beim Schließen des Tabs.
Häufige Läufe als Tasks in haus-it-ansible/.vscode/tasks.json, Start mit Strg+Shift+B.
Nach einem Neustart der VM ist das Vault-Passwort weg (kein [vault] im Prompt).

### Vault-Passwort für Ansible

* `vault-unlock` einmal je Arbeitstag bzw. nach jedem Start der VM. `VAULT_TTL=<sekunden>` ändert die Dauer.
* `vault-lock` sperrt vorzeitig.
* `vault-pass` liest nur aus dem Keyring und fragt nie; es ist das `vault_password_file` in `haus-it-ansible`.
* `vault-pass-none` gibt nur einen Platzhalter aus. Für Prüfungen per `ANSIBLE_VAULT_PASSWORD_FILE`, nie als `vault_password_file` in `ansible.cfg`: `ansible-vault create`/`encrypt` würde sonst mit dem Platzhalter verschlüsseln.

### KeePass-Masterpasswort für Ansible

* Ansible liest Geheimnisse direkt aus `Haus-IT-technical.kdbx`, aber nur, wenn es eines auf einen Host schreibt, das dort fehlt. Normale Läufe brauchen die KDBX nicht.
* Bricht ein Lauf mit „KDBX gesperrt“ ab: `kdbx-unlock`, Lauf wiederholen. `KDBX_TTL=<sekunden>` ändert die Dauer (Standard 15 Minuten).
* `kdbx-unlock` öffnet die Datenbank vor dem Speichern einmal zur Probe (`python3-pykeepass`); ein falsches Passwort wird nicht gespeichert. `KDBX_FILE=<pfad>` nimmt eine andere Datenbank.
* `kdbx-lock` sperrt vorzeitig.
* `kdbx-pass` liest nur aus dem Keyring und fragt nie; `haus-it-ansible` holt damit `keepass_psw`.
* Kein Teil von ansible-vault: Das Vault-Passwort liegt den ganzen Tag im Keyring, die KDBX enthält mehr (u. a. den Schlüssel der User-CA).
