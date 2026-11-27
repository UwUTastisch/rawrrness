#!/usr/bin/env bash
# create-vm.sh - (re)create the rawrrness host VM on Proxmox VE. Run as root on the PVE node.
#
# - Fedora Cloud image, headless, sized for a small test setup (change the variables below).
# - A separate data disk (scsi1 -> /data) holds the rawrrness repo and all state. It survives
#   re-runs of this script: the disk is parked under a name 'qm destroy --purge' ignores.
# - cloud-init user data is rendered from ../cloud-init/user-data.yaml.in with your SSH keys and
#   password hashes. Nothing personal is stored in this repo.
#
# Usage:  SSH_KEYS_FILE=~/.ssh/id_ed25519.pub ./create-vm.sh
#         (asks for the admin and rawrr passwords unless *_PASSWORD_HASH are set)

set -euo pipefail          # no -x: it would print the password hashes

VMID="${VMID:-9100}"
NAME="${NAME:-rawrr-host}"
STORAGE="${STORAGE:-local-lvm}"
VG="${VG:-pve}"                       # LVM volume group behind $STORAGE (default PVE install)
PARK_LV="${PARK_LV:-rawrr-data-keep}" # must NOT start with vm-<vmid>- so --purge ignores it
BRIDGE="${BRIDGE:-vmbr0}"
VLAN_TAG="${VLAN_TAG:-}"              # empty = no VLAN tag
MEMORY="${MEMORY:-8192}"              # MiB
CORES="${CORES:-4}"
SYSTEM_DISK_SIZE="${SYSTEM_DISK_SIZE:-20G}"
DATA_DISK_SIZE="${DATA_DISK_SIZE:-40}"  # GiB, integer only ('qm set storage:<int>')
SSH_KEYS_FILE="${SSH_KEYS_FILE:-$HOME/.ssh/id_ed25519.pub}"

IMAGE="Fedora-Cloud-Base-Generic-42-1.1.x86_64.qcow2"
IMAGE_URL="https://download.fedoraproject.org/pub/fedora/linux/releases/42/Cloud/x86_64/images/${IMAGE}"
SNIPPET="rawrr-user-data-${VMID}.yaml"
HERE="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE="$HERE/../cloud-init/user-data.yaml.in"

die() { echo "error: $*" >&2; exit 1; }
[[ -r "$SSH_KEYS_FILE" ]] || die "SSH_KEYS_FILE not readable: $SSH_KEYS_FILE"
[[ -r "$TEMPLATE" ]] || die "template not found: $TEMPLATE"
command -v openssl >/dev/null || die "openssl missing"

hash_password() {  # hash_password <label> -> SHA-512 crypt hash on stdout
  local pw1 pw2
  read -rsp "Password for $1: " pw1; echo >&2
  read -rsp "Repeat: " pw2; echo >&2
  [[ "$pw1" == "$pw2" && -n "$pw1" ]] || die "passwords empty or different"
  printf '%s' "$pw1" | openssl passwd -6 -stdin
}
ADMIN_PASSWORD_HASH="${ADMIN_PASSWORD_HASH:-$(hash_password "admin (sudo, SSH key login)")}"
RAWRR_PASSWORD_HASH="${RAWRR_PASSWORD_HASH:-$(hash_password "rawrr (Cockpit login only)")}"

# --- render cloud-init user data into the snippets storage (root-only readable) ---
render() {
  local tpl keys
  tpl="$(<"$TEMPLATE")"
  keys="$(grep -v '^\s*$' "$SSH_KEYS_FILE" | sed 's/^/      - /')"
  shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: keep '&' literal
  tpl="${tpl//@SSH_KEYS@/$keys}"
  tpl="${tpl//@ADMIN_PASSWORD_HASH@/$ADMIN_PASSWORD_HASH}"
  tpl="${tpl//@RAWRR_PASSWORD_HASH@/$RAWRR_PASSWORD_HASH}"
  install -d -m 0755 /var/lib/vz/snippets
  ( umask 077; printf '%s\n' "$tpl" > "/var/lib/vz/snippets/$SNIPPET" )
}
render

install -d /var/lib/vz/template/qcow2
cd /var/lib/vz/template/qcow2
[[ -f "$IMAGE" ]] || wget "$IMAGE_URL"

# --- keep the data disk across a rebuild: detach, park the LV, destroy the rest ---
if qm status "$VMID" &>/dev/null; then
  qm stop "$VMID" || true
  DATA_VOL="$(qm config "$VMID" | sed -n "s|^scsi1: *${STORAGE}:\([^,]*\).*|\1|p")"
  if [[ -n "${DATA_VOL:-}" ]]; then
    echo "Parking data disk ${DATA_VOL} as ${PARK_LV}"
    qm set "$VMID" --delete scsi1
    lvrename "${VG}/${DATA_VOL}" "${VG}/${PARK_LV}"
  fi
  qm destroy "$VMID" --purge --destroy-unreferenced-disks 1 || true
fi

NET_OPTS="virtio,bridge=${BRIDGE},firewall=1"
[[ -n "$VLAN_TAG" ]] && NET_OPTS="${NET_OPTS},tag=${VLAN_TAG}"

qm create "$VMID" --name "$NAME" --memory "$MEMORY" --cores "$CORES" --cpu host \
  --machine q35 --bios ovmf --agent enabled=1 --net0 "$NET_OPTS" --onboot 1
qm importdisk "$VMID" "$IMAGE" "$STORAGE"
qm set "$VMID" --scsihw virtio-scsi-single --scsi0 "${STORAGE}:vm-${VMID}-disk-0"
qm resize "$VMID" scsi0 "$SYSTEM_DISK_SIZE"
qm set "$VMID" --efidisk0 "${STORAGE}:1" --ide2 "${STORAGE}:cloudinit" \
  --boot order=scsi0 --serial0 socket --vga serial0 --ipconfig0 ip=dhcp

# --- data disk: reattach the parked one, or create a new one ---
if lvs "${VG}/${PARK_LV}" &>/dev/null; then
  idx=0
  while lvs --noheadings -o lv_name "$VG" 2>/dev/null | tr -d ' ' | grep -qx "vm-${VMID}-disk-${idx}"; do
    idx=$((idx + 1))
  done
  echo "Restoring parked data disk as vm-${VMID}-disk-${idx}"
  lvrename "${VG}/${PARK_LV}" "${VG}/vm-${VMID}-disk-${idx}"
  qm set "$VMID" --scsi1 "${STORAGE}:vm-${VMID}-disk-${idx}"
else
  echo "No parked data disk; creating ${DATA_DISK_SIZE}G"
  qm set "$VMID" --scsi1 "${STORAGE}:${DATA_DISK_SIZE}"
fi

qm set "$VMID" --tags rawrrness,fedora --cicustom "user=local:snippets/${SNIPPET}"

echo
echo "VM $VMID ($NAME) created. Start it with: qm start $VMID"
echo "The data disk (scsi1 -> /data) survives re-runs of this script."
echo "Next: tested-host-vm/README.md, section 'After the first boot'."
