#!/usr/bin/env sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "error: run with doas or as root" >&2
    exit 1
fi

BASE_DIR="$(pwd)"
ISO_DIR="$BASE_DIR/iso-root"
OUT_ISO="$BASE_DIR/imagelinux-v3.25.1-x86_64.iso"
WORK_ROOT="/tmp/imagelinux-iso-rootfs"
INITRD_DIR="/tmp/imagelinux-initrd"

echo "==> [1/4] Building custom ImageLinux Live kernel and initramfs..."
rm -rf "$WORK_ROOT" "$INITRD_DIR"
mkdir -p "$WORK_ROOT/etc/apk" "$WORK_ROOT/tmp" "$INITRD_DIR" "$ISO_DIR/boot/grub" "$ISO_DIR/boot/isolinux" "$ISO_DIR/imagelinux/extensions"
cp /etc/apk/repositories "$WORK_ROOT/etc/apk/repositories"

apk --root "$WORK_ROOT" --initdb --allow-untrusted add \
    busybox linux-lts zstd tar kmod blkid || true

KVER=$(ls "$WORK_ROOT/lib/modules" | head -n1)
mkdir -p "$INITRD_DIR/bin" "$INITRD_DIR/sbin" "$INITRD_DIR/usr/bin" "$INITRD_DIR/lib/modules" \
         "$INITRD_DIR/proc" "$INITRD_DIR/sys" "$INITRD_DIR/dev" "$INITRD_DIR/media/cdrom" "$INITRD_DIR/sysroot"

cp -a "$WORK_ROOT/bin/busybox" "$INITRD_DIR/bin/"
for cmd in sh mount umount mkdir sleep switch_root ln rm cp mv ls cat echo grep mdev modprobe sed chown chmod find; do
    ln -sf busybox "$INITRD_DIR/bin/$cmd"
done
cp -a "$WORK_ROOT/usr/bin/zstd" "$INITRD_DIR/usr/bin/" 2>/dev/null || cp -a /usr/bin/zstd "$INITRD_DIR/usr/bin/" 2>/dev/null || true
cp -a "$WORK_ROOT/bin/tar" "$INITRD_DIR/bin/" 2>/dev/null || cp -a "$WORK_ROOT/usr/bin/tar" "$INITRD_DIR/bin/" 2>/dev/null || cp -a /usr/bin/tar "$INITRD_DIR/bin/" 2>/dev/null || cp -a /bin/tar "$INITRD_DIR/bin/" 2>/dev/null || true
cp -a "$WORK_ROOT/lib/modules/$KVER" "$INITRD_DIR/lib/modules/"
cp -a "$WORK_ROOT/lib/ld-musl-"* "$INITRD_DIR/lib/" 2>/dev/null || true
cp -a "$WORK_ROOT/usr/lib/libzstd"* "$INITRD_DIR/lib/" 2>/dev/null || true
cp -a /usr/lib/libzstd* /usr/lib/libacl* /usr/lib/libattr* "$INITRD_DIR/lib/" 2>/dev/null || true

cat << 'INITEOF' > "$INITRD_DIR/init"
#!/bin/sh
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev

echo "==> ImageLinux Live Boot: loading storage modules..."
for mod in loop squashfs overlay virtio_net e1000 e1000e r8169 ext4 vfat fat nls_cp437 nls_iso8859_1 ext4 vfat fat nls_cp437 nls_iso8859_1 isofs cdrom sr_mod sd_mod usb-storage virtio_blk virtio_pci virtio_input usbhid hid_generic evdev psmouse ahci nvme; do
    modprobe "$mod" 2>/dev/null || true
done

sleep 2
FOUND=""
for i in 1 2 3 4 5 6 7 8 9 10; do
    for dev in /dev/sr0 /dev/sr1 /dev/cdrom /dev/vda /dev/vdb /dev/sda /dev/sdb; do
        if [ -b "$dev" ] && mount -t iso9660 -o ro "$dev" /media/cdrom 2>/dev/null; then
            if [ -f /media/cdrom/imagelinux/image-root.tar.zst ]; then
                FOUND="1"
                break 2
            fi
            umount /media/cdrom 2>/dev/null || true
        fi
    done
    sleep 1
done

if [ -z "$FOUND" ]; then
    echo "ERROR: Could not find ImageLinux Live medium!"
    exec /bin/sh
fi

echo "==> Extracting image-root.tar.zst into RAM (tmpfs)..."
mkdir -p /lower-root /rw /mnt/persist-dev /mnt/persist-img
mount -t tmpfs -o size=75% tmpfs /lower-root
zstd -dc /media/cdrom/imagelinux/image-root.tar.zst | tar -xpf - -C /lower-root
[ -f /lower-root/overlay/etc/motd ] && cp -f /lower-root/overlay/etc/motd /lower-root/etc/motd
[ -d /lower-root/overlay ] && cp -af /lower-root/overlay/. /lower-root/

UPPER_DIR="/rw/upper"
WORK_DIR="/rw/work"
mount -t tmpfs -o size=50% tmpfs /rw
mkdir -p "$UPPER_DIR" "$WORK_DIR"

echo "==> Scanning partitions for /imagelinux-save.img..."
for pdev in /dev/sd[a-z][0-9]* /dev/vd[a-z][0-9]* /dev/nvme[0-9]*p[0-9]*; do
    [ -b "$pdev" ] || continue
    if mount -o rw "$pdev" /mnt/persist-dev 2>/dev/null; then
        if [ -f /mnt/persist-dev/imagelinux-save.img ]; then
            if mount -o loop,rw /mnt/persist-dev/imagelinux-save.img /mnt/persist-img 2>/dev/null; then
                mkdir -p /mnt/persist-img/upper /mnt/persist-img/work
                UPPER_DIR="/mnt/persist-img/upper"
                WORK_DIR="/mnt/persist-img/work"
                echo "==> Persistent workspace mounted from $pdev (/imagelinux-save.img)"
                break
            fi
        fi
        umount /mnt/persist-dev 2>/dev/null || true
    fi
done

mount -t overlay overlay -o "lowerdir=/lower-root,upperdir=$UPPER_DIR,workdir=$WORK_DIR" /sysroot

mkdir -p /sysroot/run/imagelinux/rw /sysroot/image/extensions /sysroot/mnt/cdrom
ln -sfn "$UPPER_DIR" /sysroot/run/imagelinux/rw/upper

echo "==> Staging Live extensions (MATE + polkit)..."
cp /media/cdrom/imagelinux/extensions/*.img /sysroot/image/extensions/ 2>/dev/null || true
printf "mate\npolkit\n" > /sysroot/image/active-extensions.conf

mount --move /media/cdrom /sysroot/mnt/cdrom

ln -sf /etc/init.d/udev /sysroot/etc/runlevels/sysinit/udev
ln -sf /etc/init.d/udev-trigger /sysroot/etc/runlevels/sysinit/udev-trigger
ln -sf /etc/init.d/dbus /sysroot/etc/runlevels/default/dbus
ln -sf /etc/init.d/lightdm /sysroot/etc/runlevels/default/lightdm
ln -sf /etc/init.d/image-boot /sysroot/etc/runlevels/default/image-boot

cp -a /usr/lib/libgcc_s.so* /sysroot/usr/lib/ 2>/dev/null || true
for i in 0 1 2 3 4 5 6 7; do
    [ -b /sysroot/dev/loop$i ] || mknod -m 660 /sysroot/dev/loop$i b 7 $i 2>/dev/null || true
done

echo "live:x:1000:1000:ImageLinux Live:/home/live:/bin/bash" >> /sysroot/etc/passwd
echo "live::19000:0:99999:7:::" >> /sysroot/etc/shadow
echo "live:x:1000:" >> /sysroot/etc/group
sed -i 's/^wheel:.*/wheel:x:10:root,live/' /sysroot/etc/group
for grp in video input tty audio; do
    sed -i "s/^${grp}:\(.*\)/${grp}:\1,live/" /sysroot/etc/group 2>/dev/null || true
done

mkdir -p /sysroot/etc/doas.d /sysroot/etc/X11 /sysroot/usr/local/bin
echo "permit nopass :wheel" > /sysroot/etc/doas.conf
printf 'allowed_users=anybody\nneeds_root_rights=yes\n' > /sysroot/etc/X11/Xwrapper.config

printf '#!/bin/sh\nexec /bin/login -f live\n' > /sysroot/usr/local/bin/live-login
chmod +x /sysroot/usr/local/bin/live-login

if grep -q '^tty1:' /sysroot/etc/inittab; then
    sed -i 's|^tty1:.*|tty1::respawn:/sbin/getty -n -l /usr/local/bin/live-login 38400 tty1|' /sysroot/etc/inittab
else
    echo 'tty1::respawn:/sbin/getty -n -l /usr/local/bin/live-login 38400 tty1' >> /sysroot/etc/inittab
fi

mkdir -p /sysroot/home/live/.config/autostart
cat << 'XINITEOF' > /sysroot/home/live/.xinitrc
#!/bin/sh
[ -n "$XAUTHORITY" ] && [ -f "$XAUTHORITY" ] && cp -f "$XAUTHORITY" "$HOME/.Xauthority"
exec /usr/bin/dbus-launch --exit-with-session /usr/bin/mate-session
XINITEOF
chmod +x /sysroot/home/live/.xinitrc

cat << 'PROFEOF' > /sysroot/home/live/.profile
if [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
    [ -x /usr/bin/startx ] || doas /usr/bin/image boot-mount
    exec startx
fi
PROFEOF

chown -R 1000:1000 /sysroot/home/live

umount /proc /sys /dev
mkdir -p /sysroot/run/dbus /sysroot/run/udev /sysroot/etc/runlevels/sysinit
ln -sf /etc/init.d/udev /sysroot/etc/runlevels/sysinit/udev
ln -sf /etc/init.d/udev-trigger /sysroot/etc/runlevels/sysinit/udev-trigger
ln -sf /etc/init.d/udev-settle /sysroot/etc/runlevels/sysinit/udev-settle

grep -q "^dbus:" /sysroot/etc/group || echo "dbus:x:81:" >> /sysroot/etc/group
grep -q "^dbus:" /sysroot/etc/passwd || echo "dbus:x:81:81:System message bus:/:/sbin/nologin" >> /sysroot/etc/passwd
grep -q "^polkitd:" /sysroot/etc/group || echo "polkitd:x:102:" >> /sysroot/etc/group
grep -q "^polkitd:" /sysroot/etc/passwd || echo "polkitd:x:102:102:PolicyKit daemon:/:/sbin/nologin" >> /sysroot/etc/passwd
mkdir -p /sysroot/lib/modules && cp -a /lib/modules/* /sysroot/lib/modules/ 2>/dev/null || true

exec switch_root /sysroot /sbin/init
INITEOF

chmod +x "$INITRD_DIR/init"

echo "==> [2/4] Packing initramfs and copying kernel..."
cp -a "$WORK_ROOT/boot/vmlinuz-lts" "$ISO_DIR/boot/vmlinuz-lts"
(cd "$INITRD_DIR" && find . | cpio -o -H newc | gzip -9 > "$ISO_DIR/boot/initramfs-lts")

echo "==> [3/4] Configuring GRUB / Bootloader..."
cat << 'GRUBEOF' > "$ISO_DIR/boot/grub/grub.cfg"
set timeout=3
set default=0

menuentry "ImageLinux v3.25.1 (RAM Workspace)" {
    linux /boot/vmlinuz-lts quiet
    initrd /boot/initramfs-lts
}
GRUBEOF

echo "==> [4/4] Building hybrid ISO ($OUT_ISO)..."
grub-mkrescue -o "$OUT_ISO" "$ISO_DIR" -- -volid "IMAGELINUX_V3_25_1"

rm -rf "$WORK_ROOT" "$INITRD_DIR"
echo "[OK] ISO ready: $OUT_ISO ($(du -h "$OUT_ISO" | cut -f1))"
