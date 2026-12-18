# Hardware, disk layout and boot for an OCI VM.Standard.A1.Flex instance
# (paravirtualized boot volume, UEFI).
{ lib, modulesPath, ... }:
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  disko.devices.disk.main = {
    type = "disk";
    device = "/dev/sda";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "512M";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };

  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 10;
  };
  # also installs the removable-media fallback loader, so no NVRAM entry is needed
  boot.loader.efi.canTouchEfiVariables = false;

  boot.initrd.availableKernelModules = [ "xhci_pci" "virtio_pci" "virtio_scsi" "usbhid" "sd_mod" ];
  # OCI serial console
  boot.kernelParams = [ "console=tty0" "console=ttyAMA0,115200" ];

  networking.useDHCP = lib.mkDefault true;

  zramSwap.enable = true;
}
