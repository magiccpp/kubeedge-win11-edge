#!/usr/bin/env bash
# Build the config ISO and create the win11-edge KVM guest on nuc2 (unattended install).
set -euo pipefail
D=~/kubeedge/win11vm
cd $D
ISO=$D/win11-ltsc-eval.iso
VM=win11-edge
export LIBVIRT_DEFAULT_URI=qemu:///system

# --- config ISO -------------------------------------------------------------
[ -f vm-password ] || (umask 077; head -c 18 /dev/urandom | base64 | tr -d '/+=' | cut -c1-16 > vm-password; sed -i 's/$/aA1!/' vm-password)
rm -rf cfg && mkdir -p cfg/payload
sed "s|@@PASSWORD@@|$(cat vm-password)|g" autounattend.xml > cfg/autounattend.xml
cp setup.ps1 cfg/
cat ~/.ssh/id_ed25519.pub > cfg/authorized_keys
[ -f extra_keys.pub ] && cat extra_keys.pub >> cfg/authorized_keys
if [ ! -f OpenSSH-Win64.zip ]; then
  url=$(curl -s https://api.github.com/repos/PowerShell/Win32-OpenSSH/releases/latest | grep -oE 'https://[^"]*OpenSSH-Win64\.zip' | head -1)
  echo "OpenSSH: $url"; curl -fsSL -o OpenSSH-Win64.zip "$url"
fi
cp OpenSSH-Win64.zip cfg/
cp payload/* cfg/payload/
xorriso -as mkisofs -quiet -J -r -V CFG -o cfg.iso cfg
chmod 600 cfg.iso; ls -la cfg.iso

# --- access for the qemu user -------------------------------------------------
setfacl -m u:libvirt-qemu:x $HOME ~/kubeedge $D

# --- VM -----------------------------------------------------------------------
if virsh dominfo $VM >/dev/null 2>&1; then echo "VM $VM already exists"; exit 0; fi
virt-install --name $VM --osinfo win11 \
  --memory 16384 --vcpus 8 --cpu host-passthrough --machine q35 \
  --boot firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
  --disk path=$D/win11-edge.qcow2,size=120,format=qcow2,bus=sata \
  --cdrom $ISO \
  --disk path=$D/cfg.iso,device=cdrom,bus=sata \
  --network network=default,model=e1000e \
  --graphics vnc,listen=127.0.0.1 --video vga \
  --noautoconsole --wait 0
# "Press any key to boot from CD or DVD..."
for i in $(seq 1 25); do virsh send-key $VM KEY_ENTER >/dev/null 2>&1 || true; sleep 1; done
virsh list --all
