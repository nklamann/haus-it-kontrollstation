#!/usr/bin/env bash
# Bootstrap of the Ansible control node: Debian 13 in VirtualBox.
#
# Run as root:  bash bootstrap.sh
# Prepares the VM only: packages, shared user, sshd with the user CA, vault
# scripts, shell comfort, keys. It does not install Ansible (the Ansible repo brings its own
# venv) and does not clone anything. Idempotent: run it again after changes.
#
# Needs next to this script:
#   haus-it-user-ca.pub  user CA: who may log in (principal = account name)
#   haus-it-host-ca.pub  host CA: which managed hosts are trusted
set -euo pipefail

readonly ADMIN_USER=entwickler
# Repositories at GitHub; each gets its own deploy key (GitHub allows a key
# for one repository only) and an SSH host alias github-<repo>.
readonly REPOS=(haus-it-kontrollstation haus-it-ansible)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly HERE
readonly USER_CA="$HERE/haus-it-user-ca.pub"
readonly HOST_CA="$HERE/haus-it-host-ca.pub"
readonly USER_CA_VM=/etc/ssh/haus-it-user-ca.pub

die() { echo "FEHLER: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
as_admin() { sudo -H -u "$ADMIN_USER" "$@"; }

# --- checks ------------------------------------------------------------------
[[ $EUID -eq 0 ]] || die "als root ausführen"
# shellcheck source=/dev/null
. /etc/os-release
version="${VERSION_ID:-0}"
[[ ${ID:-} == debian && ${version%%.*} -ge 13 ]] \
  || die "erwartet Debian 13 oder neuer, gefunden: ${PRETTY_NAME:-unbekannt}"
for ca in "$USER_CA" "$HOST_CA"; do
  [[ -r $ca ]] || die "$ca fehlt (siehe README.md, Abschnitt SSH-CAs anlegen)"
done
[[ -r /proc/sys/kernel/keys/persistent_keyring_expiry ]] \
  || die "Kernel ohne persistente Keyrings, vault-unlock würde nicht funktionieren"

# --- packages ----------------------------------------------------------------
step "Pakete"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
# python3-venv: the Ansible repo creates its venv itself
# sshpass: ansible -k (password login of the installation user on new hosts)
# python3-pykeepass: kdbx-unlock checks the password before storing it
apt-get install -y -q --no-install-recommends \
  openssh-server openssh-client git python3 python3-venv keyutils sudo \
  curl ca-certificates rsync less bash-completion sshpass locales \
  python3-pykeepass
# VirtualBox Guest Additions build their kernel modules, also after kernel updates
apt-get install -y -q --no-install-recommends \
  build-essential linux-headers-amd64 bzip2
# en_US.UTF-8: the git extension of VS Code runs git and the pre-commit hooks
# with LC_ALL=en_US.UTF-8; Ansible refuses to start without that locale.
sed -i 's/^# *en_US.UTF-8 UTF-8$/en_US.UTF-8 UTF-8/' /etc/locale.gen
grep -qx 'en_US.UTF-8 UTF-8' /etc/locale.gen \
  || echo 'en_US.UTF-8 UTF-8' >>/etc/locale.gen
locale -a | grep -qx 'en_US.utf8' || locale-gen
for ca in "$USER_CA" "$HOST_CA"; do
  ssh-keygen -l -f "$ca" >/dev/null || die "$ca ist kein öffentlicher SSH-Schlüssel"
done

# --- shared user -------------------------------------------------------------
step "Benutzer $ADMIN_USER"
if ! id "$ADMIN_USER" &>/dev/null; then
  useradd --create-home --shell /bin/bash \
    --comment "Ansible-Kontrollstation (personenunabhängig)" "$ADMIN_USER"
fi
# '*' instead of the locked '!': no password, but not treated as a locked account
usermod -p '*' "$ADMIN_USER"
HOME_DIR="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
readonly HOME_DIR

# --- VirtualBox Guest Additions ----------------------------------------------
# Not in Debian main: installed from the Guest Additions CD of VirtualBox
# (Devices > Insert Guest Additions CD image). Without the CD this step only
# reports; installed additions are kept.
step "VirtualBox Guest Additions"
if command -v VBoxControl &>/dev/null; then
  echo "installiert: $(VBoxControl --nologo --version)"
elif blkid /dev/sr0 &>/dev/null; then
  cdrom="$(mktemp -d)"
  mount -o ro /dev/sr0 "$cdrom"
  [[ -f $cdrom/VBoxLinuxAdditions.run ]] \
    || { umount "$cdrom"; die "CD in /dev/sr0 ist nicht die Guest-Additions-CD"; }
  # Exits non-zero if the running modules can only be replaced by a reboot.
  sh "$cdrom/VBoxLinuxAdditions.run" --nox11 \
    || echo "WARNUNG: Installer meldet einen Fehler, nach Neustart prüfen: VBoxControl --version"
  umount "$cdrom"
  rmdir "$cdrom"
else
  echo "WARNUNG: keine Guest-Additions-CD eingelegt, übersprungen (README.md, VM installieren)."
fi
# Shared folders: the installer creates the group vboxsf.
if getent group vboxsf &>/dev/null; then
  usermod -aG vboxsf "$ADMIN_USER"
fi

# The ansible key on this VM is root on all hosts anyway, sudo adds nothing.
sudoers="$(mktemp)"
echo "$ADMIN_USER ALL=(ALL) NOPASSWD: ALL" >"$sudoers"
visudo -cqf "$sudoers" || die "sudoers ungültig"
install -m 0440 "$sudoers" "/etc/sudoers.d/$ADMIN_USER"
rm -f "$sudoers"

# --- sshd: certificates only -------------------------------------------------
step "sshd"
install -m 0644 "$USER_CA" "$USER_CA_VM"
install -d -m 0755 /etc/ssh/principals
echo "$ADMIN_USER" >"/etc/ssh/principals/$ADMIN_USER"
chmod 0644 "/etc/ssh/principals/$ADMIN_USER"
readonly SSHD_CONF=/etc/ssh/sshd_config.d/10-haus-it.conf
cat >"$SSHD_CONF" <<EOF
# Written by haus-it-kontrollstation/bootstrap.sh
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthorizedKeysFile none
TrustedUserCAKeys $USER_CA_VM
AuthorizedPrincipalsFile /etc/ssh/principals/%u
AcceptEnv GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
EOF
if ! sshd -t; then
  rm -f "$SSHD_CONF"
  die "sshd-Konfiguration ungültig, $SSHD_CONF wieder entfernt"
fi
systemctl reload ssh

# --- vault password in the kernel keyring ------------------------------------
step "vault-unlock, vault-lock, vault-pass, vault-pass-none"
install -m 0755 "$HERE"/bin/vault-unlock "$HERE"/bin/vault-lock "$HERE"/bin/vault-pass \
  "$HERE"/bin/vault-pass-none /usr/local/bin/

# --- KeePassXC master password in the kernel keyring -------------------------
step "kdbx-unlock, kdbx-lock, kdbx-pass"
install -m 0755 "$HERE"/bin/kdbx-unlock "$HERE"/bin/kdbx-lock "$HERE"/bin/kdbx-pass \
  /usr/local/bin/

# --- git ---------------------------------------------------------------------
step "git"
git config --system init.defaultBranch main
# Author only from GIT_AUTHOR_* / GIT_COMMITTER_* (SetEnv of the SSH client),
# never guessed from user and host name: without them, git refuses to commit.
git config --system user.useConfigOnly true

# --- shell comfort of the shared user ----------------------------------------
step "Shell von $ADMIN_USER"
readonly BASHRC_VM=/usr/local/share/haus-it/bashrc
install -D -m 0644 "$HERE/shell/bashrc" "$BASHRC_VM"
source_line="[[ -r $BASHRC_VM ]] && . $BASHRC_VM"
if ! grep -qxF "$source_line" "$HOME_DIR/.bashrc" 2>/dev/null; then
  printf '\n# haus-it-kontrollstation\n%s\n' "$source_line" >>"$HOME_DIR/.bashrc"
  chown "$ADMIN_USER:" "$HOME_DIR/.bashrc"
fi

# --- keys and SSH client of the shared user ----------------------------------
step "Schlüssel und SSH-Client von $ADMIN_USER"
install -d -m 0700 -o "$ADMIN_USER" -g "$ADMIN_USER" "$HOME_DIR/.ssh"
host="$(hostname -s)"
newkey() { # <file> <comment>
  [[ -f $HOME_DIR/.ssh/$1 ]] \
    || as_admin ssh-keygen -q -t ed25519 -N '' -C "$2" -f "$HOME_DIR/.ssh/$1"
}
for repo in "${REPOS[@]}"; do
  newkey "deploy_$repo" "$ADMIN_USER@$host deploy $repo"
done
newkey ansible_ed25519 "ansible@$host"

config="$HOME_DIR/.ssh/config"
if [[ ! -f $config ]]; then
  {
    echo "# Written by haus-it-kontrollstation/bootstrap.sh"
    for repo in "${REPOS[@]}"; do
      cat <<EOF
Host github-$repo
  HostName github.com
  User git
  IdentityFile ~/.ssh/deploy_$repo
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
EOF
    done
  } >"$config"
  chown "$ADMIN_USER:" "$config"
  chmod 0600 "$config"
fi

# Managed hosts with a certificate of the host CA are trusted without
# individual known_hosts entries.
known="$HOME_DIR/.ssh/known_hosts"
ca_line="@cert-authority * $(cat "$HOST_CA")"
if ! grep -qxF "$ca_line" "$known" 2>/dev/null; then
  echo "$ca_line" >>"$known"
  chown "$ADMIN_USER:" "$known"
  chmod 0644 "$known"
fi

# --- next steps ----------------------------------------------------------------
step "Fertig. Nächste Schritte (README.md)"
if [[ $(passwd -S root | awk '{print $2}') != P ]]; then
  echo "WARNUNG: root hat kein Passwort. Notzugang dann nur über GRUB (README.md, Notzugänge)."
fi
echo "Deploy-Keys bei GitHub eintragen (Repository > Settings > Deploy keys, Schreibzugriff):"
for repo in "${REPOS[@]}"; do
  echo "  $repo: $(cat "$HOME_DIR/.ssh/deploy_$repo.pub")"
done
if [[ ! -f $HOME_DIR/.ssh/ansible_ed25519-cert.pub ]]; then
  cat <<EOF

Schlüssel für das Konto ansible mit der User-CA signieren und das Zertifikat
als $HOME_DIR/.ssh/ansible_ed25519-cert.pub ablegen:
  $(cat "$HOME_DIR/.ssh/ansible_ed25519.pub")
EOF
fi
