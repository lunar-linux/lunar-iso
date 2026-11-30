# Lunar Linux cloud image

The cloud image is a ready-installed Lunar system for virtual machines:
`lunar-<version>-x86_64.qcow2`. It is configured on first boot from a
cloud-init NoCloud seed, such as the Cloud-Init drive Proxmox VE attaches.

- **Firmware:** boots under BIOS (grub2) and UEFI (systemd-boot) from the same
  disk.
- **Disk:** 8 GiB virtual size, compressed qcow2. The root filesystem grows to
  fill the disk on every boot.
- **Contents:** every moonbase-core module except `linux-firmware` and
  `os-prober`. That includes sudo, qemu-guest-agent and
  [lunar-cloud-init](https://github.com/lunar-linux/lunar-cloud-init), a
  cloud-init compatible agent.
- **Ready for cloning:** no SSH host keys, an empty machine-id, root locked.

## Download

Releases are under
`https://download.lunar-linux.org/releases/<version>/x86_64/`, next to the
ISO:

```sh
curl -O https://download.lunar-linux.org/releases/<version>/x86_64/lunar-<version>-x86_64.qcow2
curl -O https://download.lunar-linux.org/releases/<version>/x86_64/lunar-<version>-x86_64.qcow2.sha256
sha256sum -c lunar-<version>-x86_64.qcow2.sha256
```

To build the image yourself, run `make cloudimage` in a lunar-iso tree after a
full build (see the README).

## Proxmox VE

### 1. Upload the image

Upload the qcow2 to a storage that has the **Import** content type enabled
(Proxmox VE 8.2 or later, Datacenter → Storage → Edit → Content). In the GUI,
use the storage's **Import** tab. From the command line:

```sh
scp lunar-<version>-x86_64.qcow2 root@pve:/var/lib/vz/import/
```

### 2. Create the VM

From the command line:

```sh
qm create 9000 --name lunar-cloud --memory 2048 --cores 2 --ostype l26 \
  --scsihw virtio-scsi-single --net0 virtio,bridge=vmbr0 \
  --scsi0 local-lvm:0,import-from=local:import/lunar-<version>-x86_64.qcow2 \
  --ide2 local-lvm:cloudinit --boot order=scsi0 \
  --serial0 socket --agent enabled=1
qm disk resize 9000 scsi0 21G
```

For UEFI instead of BIOS, add:

```sh
  --bios ovmf --machine q35 --efidisk0 local-lvm:1,efitype=4m,pre-enrolled-keys=0
```

The same in the GUI:

1. **Create VM** with the disk removed on the Disks tab. For UEFI, choose
   BIOS **OVMF (UEFI)** and machine type **q35**, and untick **Pre-Enroll
   keys** for the EFI disk.
2. **Hardware → Add → Import Hard Disk:** choose the storage and the image,
   with SCSI 0 as the bus/device.
3. **Hardware → Hard Disk → Disk Action → Resize:** enter the size to *add*.
   The image is 8 GiB, so `13` gives a 21 GiB disk.
4. **Hardware → Add → CloudInit Drive**, and **Hardware → Add → Serial Port 0**.
5. **Options → Boot Order:** make sure `scsi0` is enabled and first.
6. Fill in the **Cloud-Init** tab: user, password, SSH keys, IP configuration.

The image's disk partitions are, in order:
- a 1 MiB BIOS boot partition;
- a 1 GiB EFI system partition, mounted at `/boot`;
- the root filesystem, which fills the rest of the disk.

So `/` is about 1 GiB smaller than the disk, and `df` shows a little less
again (a 10 GiB disk shows about 8.8 GiB). For a 20 GiB `/`, make the disk
21 GiB.

### 3. Firmware notes

- **UEFI needs machine type q35.** On Proxmox's default i440fx machine, Linux
  doesn't see the Cloud-Init drive (IDE) under OVMF. The VM then boots
  without configuration: no user, no network settings.
- **Secure Boot must be off:** create the EFI disk with
  `pre-enrolled-keys=0` (GUI: untick "Pre-Enroll keys"). The image's
  bootloaders aren't signed.
- **BIOS** (SeaBIOS, the Proxmox default) needs nothing extra.

### 4. Template and clone

```sh
qm template 9000
qm clone 9000 123 --name web01 --full
qm set 123 --ciuser admin --sshkeys ~/.ssh/id_ed25519.pub --ipconfig0 ip=dhcp
qm disk resize 123 scsi0 +20G
qm start 123
```

Don't boot the VM before converting it to a template. A booted image has
already been provisioned and has its own SSH host keys. To turn a booted VM
into a template, see the last section.

Network interfaces are matched by MAC address, so the `eth0`/`net0` names
Proxmox uses don't have to match Lunar's interface names (`ens18`, …).

## Logging in

- **Default user:** `lunar`, in the `wheel` group, with passwordless sudo. The
  Cloud-Init tab's user replaces it.
- **SSH:** key login only. A password set in Proxmox works on the console but
  not over SSH, unless the user-data sets `ssh_pwauth: true`.
- **root:** locked. Keys given for root only print a message telling you to
  log in as the default user (`disable_root`).

## Consoles

Boot messages from systemd and cloud-init go to the serial console (`ttyS0`).
The graphical console shows grub, kernel messages and the login prompt. To see
the full boot:
- add a serial port to the VM;
- open **Console → xterm.js**, or run `qm terminal <vmid>` on the node.

Proxmox recommends setting **Display** to "Serial terminal 0" for cloud images.

## What cloud-init supports

The agent reads Proxmox's NoCloud seed (user, password, SSH keys, hostname,
network v1, DNS) and common `#cloud-config` keys. These include `users`,
`write_files`, `runcmd`, `bootcmd`, `growpart`, `resize_rootfs` and
`timezone`. Every key, and what each one does, is listed in
[supported-keys.md](https://github.com/lunar-linux/lunar-cloud-init/blob/main/docs/supported-keys.md).
Unsupported keys are listed on the console and make `cloud-init status`
report a recoverable error, rather than being ignored silently.

Proxmox's user-data sets `package_upgrade: true`. On Lunar that would
rebuild every module from source, so it is skipped by default. To allow it,
add `lunar: {allow_package_upgrade: true}` in a custom (`cicustom`) user-data
snippet.

Use custom user-data when the Cloud-Init tab isn't enough: put a snippet on a
storage with the "Snippets" content type, then run
`qm set <vmid> --cicustom user=local:snippets/lunar.yaml`.

## Growing the disk later

Resize the disk (`qm disk resize <vmid> scsi0 +10G`, or the GUI), then reboot.
The partition and filesystem grow on the next boot. To keep a fixed size, put
`growpart: {mode: off}` and `resize_rootfs: false` in the user-data.

## Checking and troubleshooting

```sh
cloud-init status --long      # done / error, and the datasource used
sudo less /var/log/cloud-init.log /var/log/cloud-init-output.log
journalctl -b -u cloud-init-local -u cloud-init -u cloud-final
```

- **Nothing was configured under UEFI:** check the machine type is q35 (see
  above).
- **Passed-through hardware** (GPU, NIC, HBA) may need firmware, which the
  image leaves out to save 570 MB. Install it with `lin linux-firmware`.
- **Changing Cloud-Init settings** in Proxmox gives the VM a new instance-id.
  On the next boot, users, network and hostname are applied again, and the
  SSH host keys are regenerated, as on Ubuntu.

## Plain QEMU or libvirt

Create a seed ISO labelled `cidata` that holds `meta-data` and `user-data`,
plus `network-config` if needed:

```sh
cat > meta-data << EOF
instance-id: vm-1
local-hostname: lunar-vm
EOF
cat > user-data << EOF
#cloud-config
users:
  - default
  - name: me
    groups: [wheel]
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    ssh_authorized_keys: [ "ssh-ed25519 AAAA..." ]
EOF
xorriso -as mkisofs -o seed.iso -V cidata -J -r meta-data user-data
qemu-img create -f qcow2 -b lunar-<version>-x86_64.qcow2 -F qcow2 vm.qcow2 20G
qemu-system-x86_64 -m 2048 -accel kvm -cpu host \
  -drive file=vm.qcow2,if=virtio -drive file=seed.iso,media=cdrom \
  -nic user,model=virtio-net-pci,hostfwd=tcp::2222-:22 -serial mon:stdio -display none
```

For UEFI, add `-machine q35` and the OVMF firmware. `scripts/test-cloudimage`
in lunar-iso does all of this and checks the result.

## Making a template from a booted VM

To reuse a VM that has already booted, reset it inside the VM, then shut it
down without booting it again:

```sh
sudo cloud-init clean --logs --machine-id --seed
sudo rm -f /etc/ssh/ssh_host_*
sudo poweroff
```
